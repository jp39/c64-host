const std = @import("std");
const Frame = @import("frame.zig").Frame;

pub const default_ms: u32 = 10000;
pub const max_ms: u32 = 30000;
pub const max_frames = 16;
const max_bytes = 256 * 1024 * 1024;

/// Main-thread-only storage. Latest pixels are a view into this ring, not
/// a second copy. No worker may borrow a slot across another core frame.
pub const History = struct {
    milliseconds: u32 = default_ms,
    fps: f64 = 50,
    storage: []u8 = &.{},
    slots: []Frame = &.{},
    layout: Frame = .{},
    next: usize = 0,
    count: usize = 0,
    sequence: u64 = 0,

    pub fn deinit(self: *History, allocator: std.mem.Allocator) void {
        allocator.free(self.storage);
        allocator.free(self.slots);
        self.storage = &.{};
        self.slots = &.{};
        self.clear();
    }

    pub fn clear(self: *History) void {
        self.next = 0;
        self.count = 0;
    }

    pub fn prepare(
        self: *History,
        allocator: std.mem.Allocator,
        width: usize,
        height: usize,
        pitch: usize,
        format: c_uint,
    ) !void {
        const bpp: usize = if (format == 1) 4 else 2;
        if (format > 2 or width == 0 or height == 0 or
            width > 4096 or height > 4096 or pitch < width * bpp or
            pitch > 65536) return error.InvalidFrame;
        const bytes = pitch * height;
        if (bytes > 16 * 1024 * 1024) return error.FrameTooLarge;
        const wanted: usize = @intFromFloat(@ceil(
            self.fps * @as(f64, @floatFromInt(self.milliseconds)) / 1000,
        ));
        const capacity = @max(1, @min(wanted + 1, max_bytes / bytes));
        if (self.slots.len != capacity or self.layout.width != width or
            self.layout.height != height or self.layout.pitch != pitch or
            self.layout.format != format)
        {
            // Geometry changes invalidate old history. Allocate once, not
            // on each frame; free old storage first to respect the cap.
            self.deinit(allocator);
            self.storage = try allocator.alloc(u8, capacity * bytes);
            self.slots = try allocator.alloc(Frame, capacity);
            self.layout = .{
                .width = width,
                .height = height,
                .pitch = pitch,
                .format = format,
            };
        }
    }

    pub fn append(
        self: *History,
        allocator: std.mem.Allocator,
        data: [*]const u8,
        width: usize,
        height: usize,
        pitch: usize,
        format: c_uint,
        now_ns: u64,
    ) !Frame {
        try self.prepare(allocator, width, height, pitch, format);
        const bytes = pitch * height;
        const pixels = self.storage[self.next * bytes ..][0..bytes];
        @memcpy(pixels, data[0..bytes]);
        self.sequence += 1;
        const frame: Frame = .{
            .pixels = pixels,
            .width = width,
            .height = height,
            .pitch = pitch,
            .format = format,
            .captured_ns = now_ns,
            .sequence = self.sequence,
        };
        self.slots[self.next] = frame;
        self.next = (self.next + 1) % self.slots.len;
        self.count = @min(self.count + 1, self.slots.len);
        // Bound by elapsed host time as well as memory and frame count.
        const cutoff = now_ns -| (@as(u64, self.milliseconds) *
            std.time.ns_per_ms);
        while (self.count > 1 and self.at(0).captured_ns < cutoff) {
            self.count -= 1;
        }
        return frame;
    }

    pub fn at(self: *const History, index: usize) Frame {
        std.debug.assert(index < self.count);
        return self.slots[
            (self.next + self.slots.len - self.count + index) %
                self.slots.len
        ];
    }

    pub fn latest(self: *const History) Frame {
        return if (self.count == 0) .{} else self.at(self.count - 1);
    }

    /// Select nearest distinct frames to evenly spaced timestamp targets.
    /// Callers clone these views before returning control to the core.
    pub fn select(
        self: *const History,
        now_ns: u64,
        milliseconds: u32,
        requested: usize,
        output: *[max_frames]Frame,
    ) ![]Frame {
        if (milliseconds == 0 or milliseconds > max_ms or
            requested == 0 or requested > max_frames)
            return error.InvalidHistoryWindow;
        if (self.count == 0) return error.NoVideoFrame;
        const cutoff = now_ns -| (@as(u64, milliseconds) *
            std.time.ns_per_ms);
        var first: usize = 0;
        while (first < self.count and self.at(first).captured_ns < cutoff) {
            first += 1;
        }
        if (first == self.count) return error.NoVideoFrame;
        const count = @min(requested, self.count - first);
        const start = self.at(first).captured_ns;
        const end = self.latest().captured_ns;
        var next = first;
        for (0..count) |i| {
            const step = if (count == 1) 1 else i;
            const target = start + (end - start) * step / @max(1, count - 1);
            const last = self.count - (count - i);
            var best = next;
            while (best < last) {
                const a = self.at(best).captured_ns;
                const b = self.at(best + 1).captured_ns;
                const da = if (a > target) a - target else target - a;
                const db = if (b > target) b - target else target - b;
                if (da <= db) break;
                best += 1;
            }
            output[i] = self.at(best);
            next = best + 1;
        }
        return output[0..count];
    }
};

test "history wraps, selects distinct timestamps, and clears epochs" {
    const allocator = std.testing.allocator;
    var history: History = .{ .milliseconds = 100, .fps = 50 };
    defer history.deinit(allocator);
    const pixel = [_]u8{ 1, 2, 3, 0 };
    for (0..20) |i| {
        _ = try history.append(
            allocator,
            &pixel,
            1,
            1,
            4,
            1,
            i * 20 * std.time.ns_per_ms,
        );
    }
    var frames: [max_frames]Frame = undefined;
    const selected = try history.select(
        380 * std.time.ns_per_ms,
        100,
        4,
        &frames,
    );
    try std.testing.expectEqual(@as(usize, 4), selected.len);
    try std.testing.expectEqual(@as(u64, 15), selected[0].sequence);
    try std.testing.expectEqual(@as(u64, 20), selected[3].sequence);
    for (selected[1..], selected[0 .. selected.len - 1]) |a, b| {
        try std.testing.expect(a.captured_ns > b.captured_ns);
    }
    const latest = try history.select(
        380 * std.time.ns_per_ms,
        100,
        1,
        &frames,
    );
    try std.testing.expectEqual(@as(u64, 20), latest[0].sequence);
    const storage = history.storage.ptr;
    history.clear();
    try std.testing.expectError(
        error.NoVideoFrame,
        history.select(400 * std.time.ns_per_ms, 100, 4, &frames),
    );
    _ = try history.append(
        allocator,
        &pixel,
        1,
        1,
        4,
        1,
        400 * std.time.ns_per_ms,
    );
    try std.testing.expectEqual(storage, history.storage.ptr);
    try std.testing.expectEqual(@as(u64, 21), history.latest().sequence);
}
