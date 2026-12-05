const std = @import("std");
const Frame = @import("frame.zig").Frame;

/// Dependency-free RGB PNG with filter 0 and stored DEFLATE blocks. Files
/// are larger than compressed PNGs, but standard decoders accept them.
/// Encoding and its temporary storage belong on an observation worker.
pub fn encode(allocator: std.mem.Allocator, frame: Frame) ![]u8 {
    if (frame.pixels.len == 0) return error.NoVideoFrame;
    if (frame.width * frame.height > 4 * 1024 * 1024) {
        return error.FrameTooLarge;
    }

    const stride = 1 + frame.width * 3;
    const raw = try allocator.alloc(u8, stride * frame.height);
    defer allocator.free(raw);
    for (0..frame.height) |y| {
        raw[y * stride] = 0;
        for (0..frame.width) |x| {
            raw[y * stride + 1 + x * 3 ..][0..3].* = frame.rgb(x, y);
        }
    }

    const blocks = (raw.len + 65534) / 65535;
    const zlib_length = 2 + blocks * 5 + raw.len + 4;
    const png = try allocator.alloc(u8, 8 + 25 + 12 + zlib_length + 12);
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");

    var header: [13]u8 = .{0} ** 13;
    std.mem.writeInt(u32, header[0..4], @intCast(frame.width), .big);
    std.mem.writeInt(u32, header[4..8], @intCast(frame.height), .big);
    header[8] = 8;
    header[9] = 2;
    chunk(png[8..33], "IHDR", &header);

    // Reserve the IDAT payload in place, avoiding a third full-size buffer.
    const zlib = png[41 .. 41 + zlib_length];
    zlib[0..2].* = .{ 0x78, 0x01 };
    var source: usize = 0;
    var target: usize = 2;
    while (source < raw.len) {
        const length: u16 = @intCast(@min(65535, raw.len - source));
        zlib[target] = @intFromBool(source + length == raw.len);
        std.mem.writeInt(u16, zlib[target + 1 ..][0..2], length, .little);
        std.mem.writeInt(u16, zlib[target + 3 ..][0..2], ~length, .little);
        @memcpy(zlib[target + 5 ..][0..length], raw[source..][0..length]);
        source += length;
        target += 5 + @as(usize, length);
    }
    std.mem.writeInt(u32, zlib[target..][0..4], adler32(raw), .big);
    chunk(png[33 .. 33 + 12 + zlib_length], "IDAT", zlib);
    chunk(png[png.len - 12 ..], "IEND", "");
    return png;
}

fn chunk(output: []u8, kind: *const [4]u8, data: []const u8) void {
    std.mem.writeInt(u32, output[0..4], @intCast(data.len), .big);
    @memcpy(output[4..8], kind);
    // IDAT is already in place; do not copy overlapping slices.
    if (data.ptr != output[8..].ptr) {
        @memcpy(output[8..][0..data.len], data);
    }
    const crc = std.hash.Crc32.hash(output[4 .. 8 + data.len]);
    std.mem.writeInt(u32, output[8 + data.len ..][0..4], crc, .big);
}

fn adler32(bytes: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (bytes) |byte| {
        a = (a + byte) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

test "PNG contains padded-frame RGB rows and valid chunk checksums" {
    const allocator = std.testing.allocator;
    var frame: Frame = .{};
    defer frame.deinit(allocator);
    try frame.update(allocator, &.{
        0, 0,   255, 0, 99, 99, 99, 99,
        0, 255, 0,   0, 99, 99, 99, 99,
    }, 1, 2, 8, 1, 42);

    const bytes = try encode(allocator, frame);
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings("\x89PNG\r\n\x1a\n", bytes[0..8]);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0, 255, 0, 0, 0, 0, 255, 0 },
        bytes[48..56],
    );

    var offset: usize = 8;
    while (offset < bytes.len) {
        const length = std.mem.readInt(u32, bytes[offset..][0..4], .big);
        const end = offset + 8 + length;
        const actual = std.mem.readInt(u32, bytes[end..][0..4], .big);
        try std.testing.expectEqual(
            std.hash.Crc32.hash(bytes[offset + 4 .. end]),
            actual,
        );
        offset = end + 4;
    }
    try std.testing.expectEqual(@as(u32, 0x08ff01ff), adler32(bytes[48..56]));
}
