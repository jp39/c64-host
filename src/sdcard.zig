const std = @import("std");

pub const Device = enum { @"1541", sd2iec };
pub const Step = *const fn (u64, u8) callconv(.c) c_int;
pub const Reset = *const fn () callconv(.c) c_int;
const Insert = *const fn (?[*]const u8, usize) callconv(.c) c_int;

pub fn validSize(size: u64) bool {
    return size >= 512 and size % 512 == 0 and size <= 128 * 1024 * 1024;
}

/// Firmware stays loaded while catalog-selected, immutable cards are swapped.
/// Core shutdown precedes release of this library and its borrowed image.
pub const Drive = struct {
    library: std.DynLib,
    bytes: []u8 = &.{},
    step: Step,
    reset: Reset,
    replace: Insert,

    pub fn init(
        allocator: std.mem.Allocator,
        core_path: []const u8,
    ) !Drive {
        const path = try std.fs.path.join(allocator, &.{
            std.fs.path.dirname(core_path) orelse ".", "sd2iec-host.so",
        });
        defer allocator.free(path);
        var library = try std.DynLib.open(path);
        errdefer library.close();
        const start = library.lookup(Insert, "sd2iec_host_open") orelse
            return error.SdcardUnsupported;
        const replace = library.lookup(Insert, "sd2iec_host_insert") orelse
            return error.SdcardUnsupported;
        const step = library.lookup(Step, "sd2iec_host_step") orelse
            return error.SdcardUnsupported;
        const reset = library.lookup(Reset, "sd2iec_host_reset") orelse
            return error.SdcardUnsupported;
        if (start(null, 0) != 0) return error.SdcardInitializationFailed;
        return .{
            .library = library,
            .step = step,
            .reset = reset,
            .replace = replace,
        };
    }

    pub fn insert(
        self: *Drive,
        allocator: std.mem.Allocator,
        image: []const u8,
    ) !void {
        const fd = try std.posix.open(image, .{
            .ACCMODE = .RDONLY,
            .NOFOLLOW = true,
            .NONBLOCK = true,
            .CLOEXEC = true,
        }, 0);
        const file: std.fs.File = .{ .handle = fd };
        defer file.close();
        const stat = try file.stat();
        if (stat.kind != .file or !validSize(stat.size) or
            (try std.posix.fstat(fd)).nlink != 1)
            return error.InvalidSdcardImage;
        const bytes = try file.readToEndAlloc(allocator, 128 * 1024 * 1024);
        errdefer allocator.free(bytes);
        if (bytes.len != stat.size) return error.SdcardImageChanged;

        if (self.replace(bytes.ptr, bytes.len) != 0)
            return error.SdcardMediaUncertain;
        allocator.free(self.bytes);
        self.bytes = bytes;
    }

    pub fn eject(self: *Drive, allocator: std.mem.Allocator) !void {
        if (self.replace(null, 0) != 0) return error.SdcardMediaUncertain;
        allocator.free(self.bytes);
        self.bytes = &.{};
    }

    pub fn deinit(self: *Drive, allocator: std.mem.Allocator) void {
        self.library.close();
        allocator.free(self.bytes);
    }
};
