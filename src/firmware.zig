const std = @import("std");

/// Fixed operator-provisioned profiles, never client-supplied ROM paths.
pub const Firmware = enum {
    stock,
    jiffydos,

    pub fn validate(self: Firmware) !void {
        if (self == .stock) return;

        // The pinned core uses 1541-II for D64 images. It looks for these
        // names beneath the libretro system directory, in its vice folder.
        const files = .{
            .{ "state/system/vice/JiffyDOS_C64.bin", 8192 },
            .{ "state/system/vice/JiffyDOS_1541-II.bin", 16384 },
        };
        inline for (files) |entry| {
            const fd = std.posix.open(entry[0], .{
                .ACCMODE = .RDONLY,
                .NOFOLLOW = true,
                .NONBLOCK = true,
            }, 0) catch return error.JiffyDosUnavailable;
            const file: std.fs.File = .{ .handle = fd };
            defer file.close();
            const info = try file.stat();
            if (info.kind != .file or info.size != entry[1]) {
                return error.JiffyDosUnavailable;
            }
        }
    }
};
