const std = @import("std");
const script = @import("script.zig");
const Request = @import("protocol.zig").Request;
const Catalog = @import("disks.zig").Catalog;

pub const Kind = enum {
    type,
    keys,
    joystick,
    insert_disk,
    label_disk,
    eject_disk,
    reset,
};

/// Fixed-size owned commands cross the thread boundary without borrowing JSON.
pub const Command = struct {
    kind: Kind,
    down: [512]bool = @splat(false),
    up: [512]bool = @splat(false),
    text: [256]u8 = @splat(0),
    text_len: usize = 0,
    release_all: bool = false,
    duration_ms: u32 = 0,
    port: u8 = 2,
    mask: u16 = 0,
    disk: usize = 0,
    readonly: bool = false,
    label: [@import("disks.zig").max_label]u8 = @splat(0),
    label_len: usize = 0,

    pub fn prepare(request: Request, catalog: *const Catalog) !Command {
        var result: Command = .{ .kind = switch (request.op) {
            .type => .type,
            .keys => .keys,
            .joystick => .joystick,
            .insert_disk => .insert_disk,
            .label_disk => .label_disk,
            .eject_disk => .eject_disk,
            .reset => .reset,
            else => return error.InvalidOperation,
        } };
        switch (result.kind) {
            .type => {
                const text = request.text orelse return error.MissingText;
                if (text.len == 0 or text.len > result.text.len) {
                    return error.InvalidTextLength;
                }
                for (text) |char| _ = try script.textKeys(char);
                @memcpy(result.text[0..text.len], text);
                result.text_len = text.len;
            },
            .keys => {
                const down = request.down orelse &.{};
                const up = request.up orelse &.{};
                if (down.len > 16 or up.len > 16) return error.TooManyKeys;
                result.release_all = request.release_all orelse false;
                if (result.release_all and (down.len > 0 or up.len > 0)) {
                    return error.InvalidKeys;
                }
                if (!result.release_all and down.len == 0 and up.len == 0) {
                    return error.InvalidKeys;
                }
                for (down) |key| result.down[try script.keyCode(key)] = true;
                for (up) |key| result.up[try script.keyCode(key)] = true;
                for (result.down, result.up) |pressed, released| {
                    if (pressed and released) return error.ConflictingKeys;
                }
                if (down.len > 0) {
                    result.duration_ms = try duration(request.duration_ms);
                } else if (request.duration_ms != null) {
                    return error.InvalidDuration;
                }
            },
            .joystick => {
                result.port = request.port orelse return error.MissingPort;
                if (result.port != 1 and result.port != 2) {
                    return error.InvalidPort;
                }
                const names = request.buttons orelse
                    return error.MissingButtons;
                result.mask = try script.buttons(names);
                if ((result.mask & 48 == 48) or (result.mask & 192 == 192)) {
                    return error.OpposingDirections;
                }
                if (result.mask != 0) {
                    result.duration_ms = try duration(request.duration_ms);
                } else if (request.duration_ms != null) {
                    return error.InvalidDuration;
                }
            },
            .insert_disk => {
                const id = request.disk_id orelse return error.MissingDiskId;
                result.disk = try catalog.find(id);
                result.readonly = request.readonly orelse false;
            },
            .label_disk => {
                const id = request.disk_id orelse return error.MissingDiskId;
                result.disk = try catalog.find(id);
                if (!catalog.isStorage(result.disk)) {
                    return error.SoftwareReadOnly;
                }
                const label = request.label orelse return error.MissingLabel;
                try @import("disks.zig").validateLabel(label);
                @memcpy(result.label[0..label.len], label);
                result.label_len = label.len;
            },
            .eject_disk, .reset => {},
        }
        return result;
    }
};

fn duration(value: ?u32) !u32 {
    const ms = value orelse return error.MissingDuration;
    if (ms == 0 or ms > 60000) return error.InvalidDuration;
    return ms;
}

/// Main-thread-only physical input. Deadlines are per key, so releasing or
/// renewing one key cannot accidentally expire another key or a modifier.
pub const Input = struct {
    keys: [512]bool = @splat(false),
    until: [512]u64 = @splat(0),
    pads: [2]u16 = .{ 0, 0 },
    pad_until: [2]u64 = .{ 0, 0 },
    text: [256]u8 = @splat(0),
    text_len: usize = 0,
    character: usize = 0,
    phase: u3 = 0,
    next_ns: u64 = 0,
    typing: bool = false,

    pub fn clearKeyboard(self: *Input, driver: anytype) !void {
        try driver.setKeys(@splat(false));
        self.keys = @splat(false);
        self.until = @splat(0);
        self.typing = false;
    }

    pub fn clear(self: *Input, driver: anytype) !void {
        try self.clearKeyboard(driver);
        self.pads = .{ 0, 0 };
        self.pad_until = .{ 0, 0 };
        driver.setPad(0, 0);
        driver.setPad(1, 0);
    }

    pub fn apply(
        self: *Input,
        command: Command,
        now: u64,
        driver: anytype,
    ) !void {
        switch (command.kind) {
            .keys => {
                // Manual keyboard input takes ownership from automated text.
                if (self.typing or command.release_all) {
                    try self.clearKeyboard(driver);
                }
                for (0..512) |key| {
                    if (command.up[key]) {
                        self.keys[key] = false;
                        self.until[key] = 0;
                    }
                    if (command.down[key]) {
                        self.keys[key] = true;
                        self.until[key] = now + command.duration_ms *
                            @as(u64, std.time.ns_per_ms);
                    }
                }
                try driver.setKeys(self.keys);
            },
            .type => {
                try self.clearKeyboard(driver);
                self.text = command.text;
                self.text_len = command.text_len;
                self.character = 0;
                self.phase = 0;
                self.next_ns = now;
                self.typing = true;
                try self.tick(now, driver);
            },
            .joystick => {
                const pad = 2 - command.port;
                self.pads[pad] = command.mask;
                self.pad_until[pad] = now + command.duration_ms *
                    @as(u64, std.time.ns_per_ms);
                driver.setPad(pad, command.mask);
            },
            else => return error.NotAnInputCommand,
        }
    }

    pub fn tick(self: *Input, now: u64, driver: anytype) !void {
        for (0..2) |pad| {
            if (self.pads[pad] != 0 and now >= self.pad_until[pad]) {
                self.pads[pad] = 0;
                driver.setPad(pad, 0);
            }
        }
        if (self.typing) {
            if (now < self.next_ns) return;
            if (self.character == self.text_len) {
                self.typing = false;
                return;
            }
            const full = try script.textKeys(self.text[self.character]);
            var modifiers: [512]bool = @splat(false);
            modifiers[304] = full[304];
            self.keys = switch (self.phase) {
                0, 2 => modifiers,
                1 => full,
                else => @splat(false),
            };
            try driver.setKeys(self.keys);
            // Settle Shift before pressing the character, then release
            // the character before Shift. Keep transitions frame-separated.
            const delays = [_]u64{ 40, 60, 40, 20 };
            // Never replay multiple physical transitions in a single frame.
            // A stall stretches typing instead of losing keyboard scans.
            const delay = delays[self.phase] * std.time.ns_per_ms;
            const stalled = now - self.next_ns > 40 * std.time.ns_per_ms;
            self.next_ns = if (stalled) now + delay else self.next_ns + delay;
            if (self.phase == 3) {
                self.phase = 0;
                self.character += 1;
            } else self.phase += 1;
            return;
        }

        var changed = false;
        for (0..512) |key| {
            if (self.keys[key] and now >= self.until[key]) {
                self.keys[key] = false;
                changed = true;
            }
        }
        if (changed) try driver.setKeys(self.keys);
    }
};

const Fake = struct {
    keys: [512]bool = @splat(false),
    pads: [2]u16 = .{ 0, 0 },
    pub fn setKeys(self: *Fake, keys: [512]bool) !void {
        self.keys = keys;
    }
    pub fn setPad(self: *Fake, pad: usize, mask: u16) void {
        self.pads[pad] = mask;
    }
};

test "independent keys renew, release, and expire without obsolete releases" {
    var input: Input = .{};
    var driver: Fake = .{};
    var shift: Command = .{ .kind = .keys, .duration_ms = 2000 };
    shift.down[304] = true;
    var a: Command = .{ .kind = .keys, .duration_ms = 100 };
    a.down['a'] = true;
    try input.apply(shift, 0, &driver);
    try input.apply(a, 10000000, &driver);
    try input.apply(a, 100000000, &driver);
    try input.tick(110000000, &driver);
    try std.testing.expect(driver.keys[304] and driver.keys['a']);

    var up: Command = .{ .kind = .keys };
    up.up[304] = true;
    try input.apply(up, 120000000, &driver);
    try std.testing.expect(!driver.keys[304] and driver.keys['a']);
    try input.tick(200000000, &driver);
    try std.testing.expect(!driver.keys['a']);
}

test "manual keys cancel text, keyboard clear leaves joysticks alone" {
    var input: Input = .{};
    var driver: Fake = .{};
    var text: Command = .{ .kind = .type, .text_len = 2 };
    @memcpy(text.text[0..2], "\"A");
    try input.apply(text, 0, &driver);
    try input.tick(0, &driver);
    try std.testing.expect(driver.keys[304] and !driver.keys['2']);
    try input.tick(40000000, &driver);
    try std.testing.expect(driver.keys['2']);
    try input.apply(.{
        .kind = .joystick,
        .port = 2,
        .mask = 129,
        .duration_ms = 500,
    }, 0, &driver);
    try input.apply(.{ .kind = .keys, .release_all = true }, 50000000, &driver);
    try input.tick(300000000, &driver);
    try std.testing.expect(!input.typing and !driver.keys[304]);
    try std.testing.expectEqual(@as(u16, 129), driver.pads[0]);
    try input.tick(500000000, &driver);
    try std.testing.expectEqual([2]u16{ 0, 0 }, driver.pads);
}
