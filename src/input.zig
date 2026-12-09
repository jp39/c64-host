const std = @import("std");
const script = @import("script.zig");
const Request = @import("protocol.zig").Request;
const Catalog = @import("disks.zig").Catalog;

pub const Kind = enum {
    type,
    keys,
    joystick,
    insert_disk,
    select_drive,
    set_sid_mode,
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
    drive: @import("sdcard.zig").Device = .@"1541",
    sid_mode: @import("protocol.zig").SidMode = .mirror,
    label: [@import("disks.zig").max_label]u8 = @splat(0),
    label_len: usize = 0,

    pub fn prepare(request: Request, catalog: *const Catalog) !Command {
        var result: Command = .{ .kind = switch (request.op) {
            .type => .type,
            .keys => .keys,
            .joystick => .joystick,
            .insert_disk => .insert_disk,
            .select_drive => .select_drive,
            .set_sid_mode => .set_sid_mode,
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
            .select_drive => {
                result.drive = request.drive orelse return error.MissingDrive;
            },
            .set_sid_mode => {
                result.sid_mode = request.mode orelse
                    return error.MissingSidMode;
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
    cadence: std.Random.DefaultPrng = std.Random.DefaultPrng.init(0x643751),

    // Keep scan-sensitive modifier guards fixed. Favor a short dwell/gap,
    // with less frequent longer strokes rather than jittering every phase.
    fn typingDelay(self: *Input) u64 {
        const random = self.cadence.random();
        const milliseconds: u64 = switch (self.phase) {
            0, 2 => 40,
            1 => switch (random.uintLessThan(u8, 8)) {
                0 => 100,
                1, 2 => 80,
                else => 60,
            },
            else => gap: {
                const character = self.text[self.character];
                // These are brief boundary pauses, not simulated thinking
                // or time spent holding Return (which could autorepeat).
                if (character == '\n' or character == '\r') {
                    break :gap 80 + random.uintLessThan(u8, 3) * @as(u64, 20);
                }
                const choice = random.uintLessThan(u8, 8);
                if (character == ' ' and choice < 2) break :gap 80;
                break :gap if (choice < 2) 40 else 20;
            },
        };
        return milliseconds * std.time.ns_per_ms;
    }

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
            const delay = self.typingDelay();
            // Never replay multiple physical transitions in a single frame.
            // A stall stretches typing instead of losing keyboard scans.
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

test "seeded typing preserves scans and sounds only on resulting edges" {
    const sound = @import("mechanical_sound.zig");
    const Driver = struct {
        keys: [512]bool = @splat(false),
        player: sound.Player,

        pub fn setKeys(self: *@This(), keys: [512]bool) !void {
            self.player.transition(self.keys, keys);
            self.keys = keys;
        }

        pub fn setPad(_: *@This(), _: usize, _: u16) void {}
    };
    var bank: [8 * sound.take_frames]i16 = @splat(3000);
    var driver: Driver = .{ .player = .{ .samples = &bank } };
    var input: Input = .{ .cadence = std.Random.DefaultPrng.init(1234) };
    var duplicate = input;
    var fake: Fake = .{};
    const text = "AA!!?? BB<>\nCC\n";
    var command: Command = .{ .kind = .type, .text_len = text.len };
    @memcpy(command.text[0..text.len], text);
    try input.apply(command, 0, &driver);
    try duplicate.apply(command, 0, &fake);

    var pcm: [16384]i16 = @splat(0);
    var dwell_seen: [3]bool = @splat(false);
    var gap_seen: [2]bool = @splat(false);
    while (input.typing) {
        const now = input.next_ns;
        const phase = input.phase;
        const character = input.character;
        const previous = driver.keys;
        const serial = driver.player.serial;
        try input.tick(now, &driver);
        try duplicate.tick(now, &fake);
        try std.testing.expectEqual(duplicate.next_ns, input.next_ns);
        try std.testing.expectEqual(fake.keys, driver.keys);
        if (!input.typing) break;

        const full = try script.textKeys(text[character]);
        var expected: [512]bool = @splat(false);
        if (phase == 1) expected = full;
        if (phase == 0 or phase == 2) expected[304] = full[304];
        try std.testing.expectEqual(expected, driver.keys);
        const delay = (input.next_ns - now) / std.time.ns_per_ms;
        switch (phase) {
            0, 2 => try std.testing.expectEqual(@as(u64, 40), delay),
            1 => {
                try std.testing.expect(delay >= 60 and delay <= 100);
                dwell_seen[(delay - 60) / 20] = true;
            },
            else => {
                try std.testing.expect(delay >= 20 and delay <= 120);
                if (delay <= 40) gap_seen[(delay - 20) / 20] = true;
                if (text[character] == '\n') {
                    try std.testing.expect(delay >= 80);
                }
            },
        }

        var edges: u64 = 0;
        for (previous, driver.keys) |was, is| {
            if (was != is) edges += 1;
        }
        try std.testing.expectEqual(serial + edges, driver.player.serial);
        // A real edge enters the next PCM, never an independent timer.
        // Drain tails so unchanged modifier phases must remain silent.
        @memset(&pcm, 0);
        driver.player.mix(&pcm, 44100);
        try std.testing.expectEqual(edges != 0, pcm[0] != 0);
        try input.tick(input.next_ns - 1, &driver);
        try std.testing.expectEqual(serial + edges, driver.player.serial);
    }
    try std.testing.expectEqual(@as(usize, text.len), input.character);
    try std.testing.expectEqual(@as([512]bool, @splat(false)), driver.keys);
    try std.testing.expectEqual([3]bool{ true, true, true }, dwell_seen);

    // Cover the distribution separately from this short text's draw order.
    input.phase = 3;
    input.character = 0;
    for (0..128) |_| {
        const gap = input.typingDelay() / std.time.ns_per_ms;
        gap_seen[(gap - 20) / 20] = true;
    }
    try std.testing.expectEqual([2]bool{ true, true }, gap_seen);

    // A long frame stretches the schedule without replaying lost scans.
    try input.apply(command, 0, &driver);
    try input.tick(std.time.ns_per_s, &driver);
    try std.testing.expectEqual(@as(u3, 2), input.phase);
    try std.testing.expect(input.next_ns > std.time.ns_per_s);
    try input.clearKeyboard(&driver);
    try input.tick(2 * std.time.ns_per_s, &driver);
    try std.testing.expect(!input.typing);
    try std.testing.expectEqual(@as([512]bool, @splat(false)), driver.keys);
}

test "SID commands require a mode and reject unrelated fields" {
    var catalog = try Catalog.init(std.testing.allocator, null, null);
    defer catalog.deinit();
    var request: Request = .{ .id = 1, .op = .set_sid_mode };

    try request.validate();
    try std.testing.expectError(
        error.MissingSidMode,
        Command.prepare(request, &catalog),
    );

    request.mode = .dual;
    const command = try Command.prepare(request, &catalog);
    try std.testing.expectEqual(.set_sid_mode, command.kind);
    try std.testing.expectEqual(.dual, command.sid_mode);

    request.text = "ignored?";
    try std.testing.expectError(error.InvalidFields, request.validate());

    request = .{ .id = 2, .op = .status, .mode = .mirror };
    try std.testing.expectError(error.InvalidFields, request.validate());
}
