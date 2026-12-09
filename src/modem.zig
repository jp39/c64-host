const std = @import("std");
const c = @import("c.zig").c;

pub const Modem = struct {
    fd: std.posix.fd_t,
    pid: c_int,
    failed: bool = false,

    pub fn start(allocator: std.mem.Allocator) !Modem {
        // Resolve relative to the installed host, not PATH or a model value.
        const executable = try std.fs.selfExeDirPathAlloc(allocator);
        defer allocator.free(executable);
        const binary = try std.fs.path.resolve(allocator, &.{
            executable, "../libexec/c64-host/tcpser",
        });
        defer allocator.free(binary);
        const binary_z = try allocator.dupeZ(u8, binary);
        defer allocator.free(binary_z);
        if (c.access(binary_z, c.X_OK) != 0) {
            std.log.err("Missing installed tcpser; " ++
                "rebuild/install the host", .{});
            return error.ModemUnavailable;
        }

        var pid: c_int = 0;
        const fd = c.c64_modem_spawn(binary_z, &pid);
        if (fd < 0) return error.ModemSpawnFailed;
        var self: Modem = .{ .fd = fd, .pid = pid };
        errdefer self.deinit();

        // Startup only: validate this child's private IP232 transport with
        // an AT exchange. No traffic or credentials are printed. Live core
        // reads/writes never block or retry commands.
        const hello = "\xff\x01ATE0\r";
        if (c.send(fd, hello.ptr, hello.len, c.MSG_NOSIGNAL) != hello.len) {
            return error.ModemHandshakeFailed;
        }
        var timer = try std.time.Timer.start();
        var response: [256]u8 = undefined;
        var used: usize = 0;
        while (timer.read() < 5 * std.time.ns_per_s) {
            if (!self.running()) return error.ModemExitedDuringStartup;
            const n = std.posix.recv(fd, response[used..], 0) catch |err|
                switch (err) {
                    error.WouldBlock => {
                        std.Thread.sleep(10 * std.time.ns_per_ms);
                        continue;
                    },
                    else => return error.ModemHandshakeFailed,
                };
            if (n == 0) return error.ModemHandshakeFailed;
            used += n;
            if (std.mem.indexOf(u8, response[0..used], "\r\nOK\r\n") != null) {
                std.log.info("Modem ready: user port, 1200 baud", .{});
                return self;
            }
            if (used == response.len) return error.ModemHandshakeFailed;
        }
        return error.ModemStartupTimeout;
    }

    pub fn running(self: *Modem) bool {
        if (self.pid <= 0) return false;
        const state = c.c64_modem_poll(self.pid);
        if (state == 0) return true;
        // A reaped or uncertain PID must never be signalled later.
        self.pid = -1;
        return false;
    }

    pub fn terminate(self: *Modem) void {
        // Live failure handling only signals; it never waits on the child.
        // Subsequent polls reap it, or shutdown performs bounded cleanup.
        if (self.pid > 0) {
            std.posix.kill(self.pid, std.posix.SIG.TERM) catch |err| {
                std.log.err("Could not stop failed modem: {s}", .{
                    @errorName(err),
                });
            };
        }
    }

    pub fn deinit(self: *Modem) void {
        std.posix.close(self.fd);
        if (self.pid > 0) c.c64_modem_stop(self.pid);
        self.pid = -1;
    }
};
