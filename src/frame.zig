const std = @import("std");

/// Pixel view, including row padding. History owns reusable ring slots;
/// clone() creates an independent copy that its recipient must deinit().
/// Never deinit a borrowed view such as Core.frame.
pub const Frame = struct {
    pixels: []u8 = &.{},
    width: usize = 0,
    height: usize = 0,
    pitch: usize = 0,
    format: c_uint = 0,
    captured_ns: u64 = 0,
    sequence: u64 = 0,

    /// Owned-frame builder for tests; live video uses History.append.
    pub fn update(
        self: *Frame,
        allocator: std.mem.Allocator,
        data: [*]const u8,
        width: usize,
        height: usize,
        pitch: usize,
        format: c_uint,
        now_ns: u64,
    ) !void {
        const bytes_per_pixel: usize = if (format == 1) 4 else 2;
        const invalid_size = width == 0 or height == 0 or
            width > 4096 or height > 4096;
        if (format > 2 or invalid_size) return error.InvalidFrame;

        const invalid_pitch = pitch < width * bytes_per_pixel or
            pitch > 65536;
        if (invalid_pitch) return error.InvalidFrame;

        // Copy before returning control to the core, which may reuse data.
        self.pixels = try allocator.realloc(self.pixels, pitch * height);
        @memcpy(self.pixels, data[0..self.pixels.len]);
        self.width = width;
        self.height = height;
        self.pitch = pitch;
        self.format = format;
        self.captured_ns = now_ns;
        self.sequence += 1;
    }

    pub fn clone(self: Frame, allocator: std.mem.Allocator) !Frame {
        var result = self;
        result.pixels = try allocator.dupe(u8, self.pixels);
        return result;
    }

    pub fn deinit(self: *Frame, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.* = .{};
    }

    pub fn rgb(self: Frame, x: usize, y: usize) [3]u8 {
        const bpp: usize = if (self.format == 1) 4 else 2;
        const pixel = self.pixels[y * self.pitch + x * bpp ..];

        // This host targets little-endian Linux. XRGB8888 is B,G,R,X in
        // memory; the two 16-bit formats require expanding packed channels.
        if (self.format == 1) {
            return .{ pixel[2], pixel[1], pixel[0] };
        }

        const word = std.mem.readInt(u16, pixel[0..2], .little);
        const is_565 = self.format == 2;
        const red_shift: u4 = if (is_565) 11 else 10;
        const green_max: u16 = if (is_565) 63 else 31;
        const red = (word >> red_shift) & 31;
        const green = (word >> 5) & green_max;
        const blue = word & 31;

        return .{
            @intCast(red * 255 / 31),
            @intCast(green * 255 / green_max),
            @intCast(blue * 255 / 31),
        };
    }

    /// Scripted observations use PPM; socket captures use the PNG encoder.
    /// Call this from the observation worker, never from a core callback.
    pub fn writePpm(
        self: Frame,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !void {
        var file = try std.fs.cwd().createFile(path, .{});
        defer file.close();

        var header: [80]u8 = undefined;
        const bytes = try std.fmt.bufPrint(
            &header,
            "P6\n{d} {d}\n255\n",
            .{ self.width, self.height },
        );
        try file.writeAll(bytes);

        // Reuse a single packed RGB row rather than allocating another image.
        const row = try allocator.alloc(u8, self.width * 3);
        defer allocator.free(row);

        for (0..self.height) |y| {
            for (0..self.width) |x| {
                row[x * 3 ..][0..3].* = self.rgb(x, y);
            }
            try file.writeAll(row);
        }
    }
};

test "owned pixels, padded rows, and three negotiated pixel formats" {
    const allocator = std.testing.allocator;
    var frame: Frame = .{};
    defer frame.deinit(allocator);

    // Padding is deliberately nonzero to catch accidental packed-row reads.
    var bytes = [_]u8{
        0, 0,   255, 0, 99, 99, 99, 99,
        0, 255, 0,   0, 99, 99, 99, 99,
    };
    try frame.update(allocator, &bytes, 1, 2, 8, 1, 42);
    bytes[2] = 0;

    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, frame.rgb(0, 0));
    try std.testing.expectEqual([3]u8{ 0, 255, 0 }, frame.rgb(0, 1));

    // An observation must survive subsequent updates of the latest frame.
    var copy = try frame.clone(allocator);
    defer copy.deinit(allocator);

    try frame.update(allocator, &.{ 0, 248 }, 1, 1, 2, 2, 43);
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, frame.rgb(0, 0));

    try frame.update(allocator, &.{ 0, 124 }, 1, 1, 2, 0, 44);
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, frame.rgb(0, 0));
    try std.testing.expectEqual(@as(u64, 42), copy.captured_ns);
    try std.testing.expectEqual(@as(u64, 1), copy.sequence);
    try std.testing.expectEqual(@as(u64, 3), frame.sequence);

    try std.testing.expectError(
        error.InvalidFrame,
        frame.update(allocator, &bytes, 100, 1, 4, 1, 0),
    );
}
