const std = @import("std");
const c = @import("c.zig").c;

pub const Modem = struct {
    fd: std.posix.fd_t,
    native: *c.struct_c64_modem,
    failed: bool = false,

    pub fn start() !Modem {
        var native: ?*c.struct_c64_modem = null;
        const fd = c.c64_modem_start(&native);
        if (fd < 0) return error.ModemStartFailed;
        std.log.info("Native modem ready: user port, 1200 baud", .{});
        return .{ .fd = fd, .native = native.? };
    }

    pub fn running(self: *Modem) bool {
        return c.c64_modem_running(self.native) != 0;
    }

    pub fn terminate(self: *Modem) void {
        c.c64_modem_terminate(self.native);
    }

    pub fn deinit(self: *Modem) void {
        c.c64_modem_stop(self.native);
        std.posix.close(self.fd);
    }
};
