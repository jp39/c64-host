const std = @import("std");

pub const capacity = 400;
pub const Text = struct {
    bytes: [capacity]u8 = @splat(0),
    len: usize = 0,

    pub fn init(value: []const u8) !Text {
        if (value.len > capacity) return error.CommentaryTooLong;
        if (!std.unicode.utf8ValidateSlice(value)) {
            return error.InvalidCommentary;
        }
        var chars = (try std.unicode.Utf8View.init(value)).iterator();
        while (chars.nextCodepoint()) |ch| {
            const control = ch < 32 or (ch >= 127 and ch <= 159);
            if (ch != '\n' and control) return error.InvalidCommentary;
        }
        var text: Text = .{ .len = value.len };
        @memcpy(text.bytes[0..value.len], value);
        return text;
    }

    pub fn slice(self: *const Text) []const u8 {
        return self.bytes[0..self.len];
    }
};

// A cosmetic latest-value mailbox, independent of input and capture receipts.
// Worker owns incoming bytes; the viewer never waits for the worker lock.
pub const Mailbox = struct {
    mutex: std.Thread.Mutex = .{},
    pending: ?Text = null,

    pub fn submit(self: *Mailbox, text: Text) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        self.pending = text;
    }

    pub fn take(self: *Mailbox) ?Text {
        if (!self.mutex.tryLock()) return null;
        defer self.mutex.unlock();
        const result = self.pending;
        self.pending = null;
        return result;
    }
};

pub const hold_ns = 6 * std.time.ns_per_s;
pub const fade_ns = 3 * std.time.ns_per_s;

pub const Caption = struct {
    text: Text = .{},
    changed_ns: u64 = 0,
    dirty: bool = true,

    pub fn set(self: *Caption, text: Text, now: u64) void {
        self.text = text;
        self.changed_ns = now;
        self.dirty = true;
    }

    pub fn alpha(self: *const Caption, now: u64) u8 {
        if (self.text.len == 0) return 0;
        const age = now -| self.changed_ns;
        if (age <= hold_ns) return 255;
        const faded = age - hold_ns;
        if (faded >= fade_ns) return 0;
        return @intCast(255 * (fade_ns - faded) / fade_ns);
    }
};

pub const max_lines = 4;
pub const Lines = struct {
    buffers: [max_lines][capacity + 1:0]u8 =
        @splat(@splat(0)),
    count: usize = 0,

    fn append(self: *Lines, value: []const u8) void {
        if (self.count == max_lines) {
            for (0..max_lines - 1) |i| self.buffers[i] = self.buffers[i + 1];
            self.count -= 1;
        }
        self.buffers[self.count] = @splat(0);
        @memcpy(self.buffers[self.count][0..value.len], value);
        self.count += 1;
    }

    pub fn get(self: *const Lines, index: usize) [:0]const u8 {
        return std.mem.sliceTo(&self.buffers[index], 0);
    }
};

// Measure actual font advances. Prefer word boundaries, but split long words
// only at UTF-8 boundaries. Retain the newest lines within a bounded card.
pub fn wrap(text: Text, width: f64, measure: anytype) Lines {
    var result: Lines = .{};
    const value = text.slice();
    var start: usize = 0;
    var end: usize = 0;
    var space: ?usize = null;
    while (end < value.len) {
        if (value[end] == '\n') {
            result.append(value[start..end]);
            end += 1;
            start = end;
            space = null;
            continue;
        }
        const size = std.unicode.utf8ByteSequenceLength(value[end]) catch
            unreachable;
        const next = end + size;
        if (end > start and measure.width(value[start..next]) > width) {
            const stop = space orelse end;
            result.append(value[start..stop]);
            start = if (space != null) stop + 1 else stop;
            while (start < value.len and value[start] == ' ') start += 1;
            end = start;
            space = null;
            continue;
        }
        if (value[end] == ' ' and end > start) space = end;
        end = next;
    }
    if (start < value.len) result.append(value[start..]);
    return result;
}

test "captions hold, fade, disappear, and can be shown again" {
    var caption: Caption = .{};
    try std.testing.expectEqual(@as(u8, 0), caption.alpha(0));

    caption.set(try Text.init("hello"), 100);
    try std.testing.expectEqual(@as(u8, 255), caption.alpha(100 + hold_ns));
    try std.testing.expectEqual(
        @as(u8, 127),
        caption.alpha(100 + hold_ns + fade_ns / 2),
    );
    try std.testing.expectEqual(
        @as(u8, 0),
        caption.alpha(100 + hold_ns + fade_ns),
    );

    caption.set(try Text.init("hello"), 100 + hold_ns + fade_ns);
    try std.testing.expectEqual(
        @as(u8, 255),
        caption.alpha(100 + hold_ns + fade_ns),
    );
    caption.set(try Text.init(""), 200);
    try std.testing.expectEqual(@as(u8, 0), caption.alpha(200));
}

const FixedWidth = struct {
    fn width(_: FixedWidth, text: []const u8) f64 {
        const count = std.unicode.utf8CountCodepoints(text) catch unreachable;
        return @floatFromInt(count * 10);
    }
};

test "captions word-wrap, split UTF-8 safely, and retain recent lines" {
    const lines = wrap(try Text.init("hello world"), 60, FixedWidth{});
    try std.testing.expectEqualStrings("hello", lines.get(0));
    try std.testing.expectEqualStrings("world", lines.get(1));

    const accented = try Text.init("\xc3\xa9\xc3\xa9\xc3\xa9");
    const unicode = wrap(accented, 20, FixedWidth{});
    try std.testing.expectEqualStrings("\xc3\xa9\xc3\xa9", unicode.get(0));
    try std.testing.expectEqualStrings("\xc3\xa9", unicode.get(1));

    const recent = wrap(try Text.init("a\nb\nc\nd\ne"), 60, FixedWidth{});
    try std.testing.expectEqual(@as(usize, 4), recent.count);
    try std.testing.expectEqualStrings("b", recent.get(0));
    try std.testing.expectEqualStrings("e", recent.get(3));
}

test "commentary is bounded, owned, latest-only, and nonblocking" {
    try std.testing.expectError(error.InvalidCommentary, Text.init("\x1b"));
    try std.testing.expectError(error.InvalidCommentary, Text.init("\xc3"));
    try std.testing.expectError(error.InvalidCommentary, Text.init("\xc2\x80"));
    try std.testing.expectError(
        error.CommentaryTooLong,
        Text.init(&(@as([capacity + 1]u8, @splat('x')))),
    );
    var mailbox: Mailbox = .{};
    try std.testing.expect(mailbox.take() == null);

    mailbox.submit(try Text.init("old"));
    mailbox.submit(try Text.init("new\nreply"));
    mailbox.mutex.lock();
    const busy = mailbox.take();
    mailbox.mutex.unlock();

    try std.testing.expect(busy == null);
    const latest = mailbox.take().?;
    try std.testing.expectEqualStrings("new\nreply", latest.slice());
    try std.testing.expect(mailbox.take() == null);
}
