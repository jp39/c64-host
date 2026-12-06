const std = @import("std");

/// Fixed operator-provisioned profiles, never client-supplied ROM paths.
pub const Firmware = enum {
    stock,
    jiffydos,

    pub fn validate(self: Firmware, system: []const u8) !void {
        if (self == .stock) return;

        // The pinned core uses 1541-II for D64 images. It looks for these
        // names beneath the libretro system directory, in its vice folder.
        const files = .{
            .{ "JiffyDOS_C64.bin", 8192 },
            .{ "JiffyDOS_1541-II.bin", 16384 },
        };
        var directory = std.fs.cwd().openDir(system, .{}) catch
            return error.JiffyDosUnavailable;
        defer directory.close();
        var vice = directory.openDir("vice", .{}) catch
            return error.JiffyDosUnavailable;
        defer vice.close();
        inline for (files) |entry| {
            const fd = std.posix.openat(vice.fd, entry[0], .{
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
