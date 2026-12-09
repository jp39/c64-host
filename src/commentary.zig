const std = @import("std");

pub const capacity = 8192;
pub const model_capacity = 128;
pub const request_capacity = 64 * 1024;
pub const Text = struct {
    bytes: [capacity]u8 = @splat(0),
    len: usize = 0,
    model: [model_capacity:0]u8 = @splat(0),
    reply: u64 = 0,

    pub fn message(value: []const u8, model: []const u8, reply: u64) !Text {
        var result = try init(value);
        if (model.len > model_capacity or
            std.mem.indexOfScalar(u8, model, '\n') != null)
        {
            return error.InvalidCommentaryModel;
        }
        _ = try init(model);
        @memcpy(result.model[0..model.len], model);
        result.reply = reply;
        return result;
    }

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
    page_started_ns: u64 = 0,
    current_page: usize = 0,
    pages: usize = 1,
    dirty: bool = true,

    pub fn set(self: *Caption, text: Text, now: u64) void {
        const fresh = text.reply == 0 or text.reply != self.text.reply;
        if (fresh) {
            self.page_started_ns = now;
            self.current_page = 0;
            self.pages = 1;
        }
        self.text = text;
        self.changed_ns = now;
        self.dirty = true;
    }

    pub fn page(self: *Caption, now: u64) usize {
        self.current_page = @min(self.current_page, self.pages - 1);
        if (self.current_page + 1 < self.pages and
            now -| self.page_started_ns >= hold_ns)
        {
            // Advance once, not by elapsed wall time: newly appended pages
            // and frames following a pause still get a full reading window.
            self.current_page += 1;
            self.page_started_ns = now;
        }
        return self.current_page;
    }

    pub fn alpha(self: *const Caption, now: u64) u8 {
        if (self.text.len == 0) return 0;
        if (self.current_page + 1 < self.pages) return 255;
        const age = now -| @max(self.changed_ns, self.page_started_ns);
        if (age <= hold_ns) return 255;
        const faded = age - hold_ns;
        if (faded >= fade_ns) return 0;
        return @intCast(255 * (fade_ns - faded) / fade_ns);
    }
};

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

test "pages begin at the start and stream updates preserve reading position" {
    var caption: Caption = .{};
    caption.set(try Text.message("first", "model", 1), 100);
    caption.pages = 3;

    try std.testing.expectEqual(@as(usize, 0), caption.page(100));
    try std.testing.expectEqual(@as(usize, 1), caption.page(100 + hold_ns));
    caption.set(
        try Text.message("first second third", "model", 1),
        100 + hold_ns,
    );
    try std.testing.expectEqual(@as(usize, 1), caption.page(100 + hold_ns));
    try std.testing.expectEqual(@as(u8, 255), caption.alpha(100 + 2 * hold_ns));
    try std.testing.expectEqual(
        @as(usize, 2),
        caption.page(100 + 2 * hold_ns),
    );
    try std.testing.expectEqual(
        @as(u8, 0),
        caption.alpha(100 + 3 * hold_ns + fade_ns),
    );

    caption.set(try Text.message("next", "other", 2), 200 + hold_ns);
    try std.testing.expectEqual(@as(usize, 0), caption.page(200 + hold_ns));
    try std.testing.expectEqualStrings(
        "other",
        std.mem.sliceTo(&caption.text.model, 0),
    );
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
