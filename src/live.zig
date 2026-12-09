const std = @import("std");
const Command = @import("input.zig").Command;
const Input = @import("input.zig").Input;
const Catalog = @import("disks.zig").Catalog;

pub const Outcome = struct {
    status: enum { accepted, applied, failed },
    applied_ns: ?u64 = null,
    @"error": ?[]const u8 = null,
};

pub const State = struct {
    now_ns: u64 = 0,
    epoch: u64 = 0,
    typing: bool = false,
    sid_mode: @import("protocol.zig").SidMode = .mirror,
    sid2_address: u16 = 0xd420,
    drive: @import("sdcard.zig").Device = .@"1541",
    sd2iec_available: bool = false,
    inserted_disk_id: ?[]const u8 = null,
};

const Record = struct {
    token: [32]u8,
    command: Command,
    outcome: Outcome = .{ .status = .accepted },
    serial: u64,
};

/// The network worker only submits owned commands and copies receipts.
/// The main thread alone owns input timing and invokes the core driver.
pub const Controller = struct {
    catalog: *Catalog,
    mutex: std.Thread.Mutex = .{},
    records: [128]?Record = @splat(null),
    queue: [32]usize = undefined,
    queued: usize = 0,
    serial: u64 = 0,
    input: Input = .{},
    state: State = .{},
    owns_controls: bool = false,
    media_ids: [2]?[]const u8 = .{ null, null },

    pub fn submit(
        self: *Controller,
        token: []const u8,
        command: Command,
    ) !Outcome {
        try validateToken(token);
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.find(token)) |index| {
            const record = self.records[index].?;
            if (!std.meta.eql(record.command, command)) {
                return error.CommandIdConflict;
            }
            return record.outcome;
        }
        if (self.queued == self.queue.len) return error.CommandQueueFull;

        // Reuse the oldest terminal receipt, never an unapplied command.
        var slot: ?usize = null;
        var oldest: u64 = std.math.maxInt(u64);
        for (self.records, 0..) |maybe, i| {
            const record = maybe orelse {
                slot = i;
                break;
            };
            if (record.outcome.status != .accepted and record.serial < oldest) {
                oldest = record.serial;
                slot = i;
            }
        }
        const index = slot orelse return error.CommandHistoryFull;
        self.serial += 1;
        self.records[index] = .{
            .token = token[0..32].*,
            .command = command,
            .serial = self.serial,
        };
        self.queue[self.queued] = index;
        self.queued += 1;
        return self.records[index].?.outcome;
    }

    fn find(self: *Controller, token: []const u8) ?usize {
        for (self.records, 0..) |maybe, i| {
            if (maybe) |record| {
                if (std.mem.eql(u8, &record.token, token)) return i;
            }
        }
        return null;
    }

    pub fn outcome(self: *Controller, token: []const u8) !Outcome {
        try validateToken(token);
        self.mutex.lock();
        defer self.mutex.unlock();
        const index = self.find(token) orelse return error.UnknownCommand;
        return self.records[index].?.outcome;
    }

    pub fn copyDisks(
        self: *Controller,
        infos: *[128]@import("disks.zig").Info,
        labels: *[128][@import("disks.zig").max_label]u8,
    ) []const @import("disks.zig").Info {
        self.mutex.lock();
        defer self.mutex.unlock();
        const source = self.catalog.infos.items;
        for (source, 0..) |info, i| {
            infos[i] = info;
            // Software labels and all IDs are immutable arena strings.
            // Copy mutable storage stickers before releasing the lock;
            // socket serialization must never borrow a changing label.
            if (self.catalog.isStorage(i)) {
                if (info.label) |label| {
                    @memcpy(labels[i][0..label.len], label);
                    infos[i].label = labels[i][0..label.len];
                }
            }
        }
        return infos[0..source.len];
    }

    pub fn status(self: *Controller) State {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.state;
    }

    pub fn service(
        self: *Controller,
        script: anytype,
        driver: anytype,
        now: u64,
    ) !void {
        // Input expiry must run even when a client holds the receipt mutex.
        if (self.owns_controls) try self.input.tick(now, driver);
        if (!self.mutex.tryLock()) return;
        defer self.mutex.unlock();
        self.state.now_ns = now;
        self.state.typing = self.input.typing;
        if (self.queued == 0) return;

        const index = self.queue[0];
        std.mem.copyForwards(
            usize,
            self.queue[0 .. self.queued - 1],
            self.queue[1..self.queued],
        );
        self.queued -= 1;
        const command = self.records[index].?.command;
        self.apply(command, script, driver, now) catch |err| {
            self.records[index].?.outcome = .{
                .status = .failed,
                .applied_ns = now,
                .@"error" = @errorName(err),
            };
            return;
        };
        self.records[index].?.outcome = .{
            .status = .applied,
            .applied_ns = now,
        };
        self.state.typing = self.input.typing;
    }

    fn apply(
        self: *Controller,
        command: Command,
        script: anytype,
        driver: anytype,
        now: u64,
    ) !void {
        // A box sticker does not touch the keyboard, current disk, or core.
        if (command.kind == .label_disk) {
            return self.catalog.labelDisk(
                command.disk,
                command.label[0..command.label_len],
            );
        }
        // The SID switch changes routing, not ownership of held input.
        // No playback guard, register replay, or implicit reset.
        if (command.kind == .set_sid_mode) {
            if (self.state.sid_mode != command.sid_mode) {
                try driver.setSidMode(command.sid_mode);
                self.state.sid_mode = command.sid_mode;
            }
            return;
        }
        if (!self.owns_controls) {
            try script.cancelControls(driver);
            self.owns_controls = true;
        }
        switch (command.kind) {
            .type, .keys, .joystick => try self.input.apply(
                command,
                now,
                driver,
            ),
            .insert_disk => {
                if (self.catalog.device(command.disk) != self.state.drive)
                    return error.WrongMediaForDrive;
                const path = try self.catalog.prepare(command.disk);
                self.state.inserted_disk_id = null;
                try driver.insertDisk(
                    path,
                    self.catalog.readonly(command.disk, command.readonly),
                );
                self.state.inserted_disk_id =
                    self.catalog.infos.items[command.disk].id;
            },
            .select_drive => {
                if (command.drive == .sd2iec and
                    !self.state.sd2iec_available)
                {
                    return error.SdcardUnavailable;
                }
                try driver.selectDrive(command.drive);
                self.media_ids[@intFromEnum(self.state.drive)] =
                    self.state.inserted_disk_id;
                self.state.drive = command.drive;
                self.state.inserted_disk_id =
                    self.media_ids[@intFromEnum(command.drive)];
            },
            .label_disk, .set_sid_mode => unreachable,
            .eject_disk => {
                try driver.ejectDisk();
                self.state.inserted_disk_id = null;
            },
            .reset => {
                try self.input.clear(driver);
                try driver.reset();
                self.state.epoch += 1;
            },
        }
    }
};

fn validateToken(token: []const u8) !void {
    if (token.len != 32) return error.InvalidCommandId;
    for (token) |char| {
        if (!std.ascii.isDigit(char) and !(char >= 'a' and char <= 'f')) {
            return error.InvalidCommandId;
        }
    }
}

const FakeDriver = struct {
    keys: [512]bool = @splat(false),
    pads: [2]u16 = .{ 0, 0 },
    resets: usize = 0,
    fail_reset: bool = false,
    fail_select: bool = false,
    selections: usize = 0,
    sid_mode: @import("protocol.zig").SidMode = .mirror,
    sid_switches: usize = 0,

    pub fn setKeys(self: *FakeDriver, keys: [512]bool) !void {
        self.keys = keys;
    }
    pub fn setPad(self: *FakeDriver, port: usize, mask: u16) void {
        self.pads[port] = mask;
    }
    pub fn insertDisk(_: *FakeDriver, _: [:0]const u8, _: bool) !void {}
    pub fn ejectDisk(_: *FakeDriver) !void {}
    pub fn selectDrive(
        self: *FakeDriver,
        _: @import("sdcard.zig").Device,
    ) !void {
        self.selections += 1;
        if (self.fail_select) return error.DriveSwitchUncertain;
    }
    pub fn setSidMode(
        self: *FakeDriver,
        mode: @import("protocol.zig").SidMode,
    ) !void {
        self.sid_mode = mode;
        self.sid_switches += 1;
    }
    pub fn reset(self: *FakeDriver) !void {
        if (self.fail_reset) return error.ResetFailed;
        self.resets += 1;
    }
};

const FakeScript = struct {
    cancelled: bool = false,
    pub fn cancelControls(self: *FakeScript, driver: anytype) !void {
        self.cancelled = true;
        try driver.setKeys(@splat(false));
        driver.setPad(0, 0);
        driver.setPad(1, 0);
    }
};

test "main-thread application, reset, failures, and nonwaiting expiry" {
    var catalog = try Catalog.init(std.testing.allocator, null, null);
    defer catalog.deinit();
    var controller: Controller = .{ .catalog = &catalog };
    var driver: FakeDriver = .{};
    var script: FakeScript = .{};

    // A worker may serialize a snapshot after the main thread relabels.
    var sticker = "OLD".*;
    try catalog.infos.append(catalog.arena.allocator(), .{
        .id = "immutable-id",
        .label = &sticker,
    });
    try catalog.entries.append(catalog.arena.allocator(), .{
        .path = "",
        .slot = 0,
    });
    var infos: [128]@import("disks.zig").Info = undefined;
    var labels: [128][@import("disks.zig").max_label]u8 = undefined;
    const snapshot = controller.copyDisks(&infos, &labels);
    @memcpy(&sticker, "NEW");
    try std.testing.expectEqualStrings("OLD", snapshot[0].label.?);

    const first = "11111111111111111111111111111111";
    var press: Command = .{ .kind = .keys, .duration_ms = 100 };
    press.down['a'] = true;
    _ = try controller.submit(first, press);
    try controller.service(&script, &driver, 0);
    try std.testing.expect(script.cancelled and driver.keys['a']);
    const applied = try controller.outcome(first);
    try std.testing.expectEqual(.applied, applied.status);
    _ = try controller.submit(first, press);
    try std.testing.expectEqual(@as(usize, 0), controller.queued);

    controller.mutex.lock();
    try controller.service(&script, &driver, 200000000);
    controller.mutex.unlock();
    try std.testing.expect(!driver.keys['a']);

    const reset = "22222222222222222222222222222222";
    _ = try controller.submit(reset, .{ .kind = .reset });
    try controller.service(&script, &driver, 300000000);
    try std.testing.expectEqual(@as(usize, 1), driver.resets);
    try std.testing.expectEqual(@as(u64, 1), controller.status().epoch);
    driver.fail_reset = true;
    const failed = "33333333333333333333333333333333";
    _ = try controller.submit(failed, .{ .kind = .reset });
    try controller.service(&script, &driver, 400000000);
    const outcome = try controller.outcome(failed);
    try std.testing.expectEqual(.failed, outcome.status);
    try std.testing.expectEqualStrings("ResetFailed", outcome.@"error".?);
}

test "drive selection preserves input, disk intent, and truthful failures" {
    var catalog = try Catalog.init(std.testing.allocator, null, null);
    defer catalog.deinit();
    var controller: Controller = .{ .catalog = &catalog };
    var driver: FakeDriver = .{};
    var script: FakeScript = .{};
    const first = "11111111111111111111111111111111";
    const second = "22222222222222222222222222222222";
    const third = "33333333333333333333333333333333";
    const fourth = "44444444444444444444444444444444";
    const select: Command = .{ .kind = .select_drive, .drive = .sd2iec };

    _ = try controller.submit(first, select);
    try controller.service(&script, &driver, 0);
    const unavailable = try controller.outcome(first);
    try std.testing.expectEqualStrings(
        "SdcardUnavailable",
        unavailable.@"error".?,
    );
    try std.testing.expectEqual(@as(usize, 0), driver.selections);
    try std.testing.expectEqual(.@"1541", controller.state.drive);

    controller.state.sd2iec_available = true;
    controller.state.inserted_disk_id = "remembered";
    var press: Command = .{ .kind = .keys, .duration_ms = 100 };
    press.down['a'] = true;
    try controller.input.apply(press, 0, &driver);
    _ = try controller.submit(second, select);
    try controller.service(&script, &driver, 50000000);
    try std.testing.expectEqual(.sd2iec, controller.state.drive);
    try std.testing.expect(controller.state.inserted_disk_id == null);
    try std.testing.expectEqualStrings("remembered", controller.media_ids[0].?);
    try std.testing.expect(driver.keys['a']);
    try std.testing.expectEqual(@as(u64, 0), controller.state.epoch);
    try std.testing.expectEqual(@as(usize, 0), driver.resets);

    // Reject mismatched media before file access or lazy allocation.
    try catalog.entries.append(catalog.arena.allocator(), .{
        .path = "unallocated.d64",
        .slot = 0,
    });
    _ = try controller.submit(third, .{ .kind = .insert_disk });
    try controller.service(&script, &driver, 60000000);
    const rejected = try controller.outcome(third);
    try std.testing.expectEqualStrings(
        "WrongMediaForDrive",
        rejected.@"error".?,
    );
    try std.testing.expect(controller.state.inserted_disk_id == null);

    driver.fail_select = true;
    const back: Command = .{ .kind = .select_drive, .drive = .@"1541" };
    _ = try controller.submit(fourth, back);
    try controller.service(&script, &driver, 70000000);
    const uncertain = try controller.outcome(fourth);
    try std.testing.expectEqualStrings(
        "DriveSwitchUncertain",
        uncertain.@"error".?,
    );
    try std.testing.expectEqual(.sd2iec, controller.state.drive);
    _ = try controller.submit(fourth, back);
    try controller.service(&script, &driver, 100000000);
    try std.testing.expectEqual(@as(usize, 2), driver.selections);
    try std.testing.expect(!driver.keys['a']);
}

test "bounded queue, receipts, and idempotent command IDs" {
    var catalog = try Catalog.init(std.testing.allocator, null, null);
    defer catalog.deinit();
    var controller: Controller = .{ .catalog = &catalog };
    const token = "0123456789abcdef0123456789abcdef";
    const command: Command = .{ .kind = .reset };
    _ = try controller.submit(token, command);
    _ = try controller.submit(token, command);
    try std.testing.expectEqual(@as(usize, 1), controller.queued);
    try std.testing.expectError(
        error.CommandIdConflict,
        controller.submit(token, .{ .kind = .eject_disk }),
    );
    try std.testing.expectError(
        error.InvalidCommandId,
        controller.outcome("bad"),
    );

    for (0..31) |i| {
        var id: [32]u8 = undefined;
        _ = try std.fmt.bufPrint(&id, "{x:0>32}", .{i});
        _ = try controller.submit(&id, command);
    }
    try std.testing.expectError(
        error.CommandQueueFull,
        controller.submit("ffffffffffffffffffffffffffffffff", command),
    );
}

test "SID switch preserves input ownership, typing, and reset intent" {
    var catalog = try Catalog.init(std.testing.allocator, null, null);
    defer catalog.deinit();
    var controller: Controller = .{ .catalog = &catalog };
    var driver: FakeDriver = .{};
    var script: FakeScript = .{};

    // A switch never cancels a script or takes over its held input.
    driver.keys['a'] = true;
    const dual: Command = .{ .kind = .set_sid_mode, .sid_mode = .dual };
    _ = try controller.submit("11111111111111111111111111111111", dual);
    try controller.service(&script, &driver, 0);

    try std.testing.expect(!script.cancelled and !controller.owns_controls);
    try std.testing.expect(driver.keys['a']);
    try std.testing.expectEqual(.dual, controller.status().sid_mode);
    try std.testing.expectEqual(.dual, driver.sid_mode);

    // Re-selecting DUAL is idempotent, including with a fresh command ID.
    _ = try controller.submit("22222222222222222222222222222222", dual);
    try controller.service(&script, &driver, 1);
    try std.testing.expectEqual(@as(usize, 1), driver.sid_switches);

    // Switching while live typing is active does not clear it or reset.
    controller.owns_controls = true;
    controller.input.typing = true;
    controller.input.text_len = 1;
    controller.input.next_ns = 100;
    _ = try controller.submit("33333333333333333333333333333333", .{
        .kind = .set_sid_mode,
        .sid_mode = .mirror,
    });
    try controller.service(&script, &driver, 2);

    try std.testing.expect(controller.status().typing);
    try std.testing.expectEqual(.mirror, driver.sid_mode);
    try std.testing.expectEqual(@as(usize, 0), driver.resets);

    _ = try controller.submit("44444444444444444444444444444444", dual);
    try controller.service(&script, &driver, 3);
    _ = try controller.submit("55555555555555555555555555555555", .{
        .kind = .reset,
    });
    try controller.service(&script, &driver, 4);

    try std.testing.expectEqual(.dual, controller.status().sid_mode);
    try std.testing.expectEqual(.dual, driver.sid_mode);
}
