const std = @import("std");

pub const Operation = enum {
    type,
    keys,
    joystick,
    release,
    insert_disk,
    eject_disk,
    snapshot,
    quit,
};

// This is trusted operator configuration, not an exposed agent protocol.
// Missing fields use neutral defaults; operation-specific rules are below.
pub const Action = struct {
    at: f64,
    op: Operation,
    text: []const u8 = "",
    keys: []const []const u8 = &.{},
    buttons: []const []const u8 = &.{},
    duration_ms: f64 = 0,
    port: u8 = 2,
    disk_id: ?[]const u8 = null,
    name: ?[]const u8 = null,
};

pub const DiskSpec = struct {
    path: []const u8,
    label: ?[]const u8 = null,
    readonly: bool = false,
};

pub const Config = struct {
    actions: []const Action = &.{},
    disks: std.json.ArrayHashMap(DiskSpec) = .{},
};

const Disk = struct {
    path: [:0]const u8,
    readonly: bool,
};

// Lane 0 is the keyboard; lanes 1 and 2 are the two libretro controllers.
// Generations invalidate old releases when a new action replaces a lane.
const State = struct {
    lane: u2,
    generation: u64,
    keys: [512]bool = @splat(false),
    pad: u16 = 0,
};

const Typing = struct {
    text: []const u8,
    generation: u64,
    character: usize = 0,
    phase: u2 = 0,
};

const Event = struct {
    at: u64,
    serial: u64,
    value: union(enum) {
        action: Action,
        state: State,
        typing: Typing,
    },
};

fn compare(_: void, a: Event, b: Event) std.math.Order {
    const order = std.math.order(a.at, b.at);
    // Preserve insertion order for events sharing a timestamp.
    return if (order == .eq) std.math.order(a.serial, b.serial) else order;
}

pub fn seconds(value: f64) !u64 {
    if (!std.math.isFinite(value) or value < 0 or value > 86400) {
        return error.InvalidTime;
    }
    return @intFromFloat(value * std.time.ns_per_s);
}

pub fn keyCode(name: []const u8) !usize {
    // Libretro keys follow SDL 1.2 symbols, not SDL2 event key codes.
    const aliases = .{
        .{ "return", 13 }, .{ "runstop", 27 },    .{ "restore", 280 },
        .{ "delete", 8 },  .{ "home", 278 },      .{ "up", 273 },
        .{ "down", 274 },  .{ "right", 275 },     .{ "left", 276 },
        .{ "shift", 304 }, .{ "commodore", 306 }, .{ "ctrl", 9 },
        .{ "space", 32 },  .{ "f1", 282 },        .{ "f2", 283 },
        .{ "f3", 284 },    .{ "f4", 285 },        .{ "f5", 286 },
        .{ "f6", 287 },    .{ "f7", 288 },        .{ "f8", 289 },
    };
    inline for (aliases) |entry| {
        if (std.mem.eql(u8, name, entry[0])) return entry[1];
    }

    if (name.len == 1 and name[0] >= 32 and name[0] < 127) {
        return std.ascii.toLower(name[0]);
    }
    return error.UnknownKey;
}

pub fn textKeys(character: u8) ![512]bool {
    var result: [512]bool = @splat(false);
    if (character == '\n' or character == '\r') {
        result[13] = true;
        return result;
    }
    if (character < 0x20 or character > 0x7e) return error.UnknownKey;

    // Use libretro's built-in C64 positional map (retrodep/arch_keymap.c),
    // not VICE's desktop sdl_pos.vkm. In this map backslash produces '=';
    // ':' is unshifted and '[' is Shift+':'. Letters yield C64 uppercase.
    // ASCII-only aliases below stand in for C64 symbols and graphics.
    const map = switch (character) {
        ':' => .{ ';', false },
        '[' => .{ ';', true },
        ';' => .{ '\'', false },
        ']' => .{ '\'', true },
        '@' => .{ '[', false },
        '*' => .{ ']', false },
        '+' => .{ '-', false },
        '-' => .{ '=', false },
        '=' => .{ '\\', false },
        '!' => .{ '1', true },
        '"' => .{ '2', true },
        '#' => .{ '3', true },
        '$' => .{ '4', true },
        '%' => .{ '5', true },
        '&' => .{ '6', true },
        '\'' => .{ '7', true },
        '(' => .{ '8', true },
        ')' => .{ '9', true },
        '<' => .{ ',', true },
        '>' => .{ '.', true },
        '?' => .{ '/', true },
        '`' => .{ 96, false }, // C64 left-arrow symbol
        '\\' => .{ @as(usize, 277), false }, // Insert -> C64 pound
        '^' => .{ 127, false }, // Delete -> C64 up-arrow symbol
        '~' => .{ 127, true }, // Shift+up-arrow -> pi
        '_' => .{ 96, false }, // C64 left-arrow symbol
        '{' => .{ ';', true },
        '}' => .{ '\'', true },
        else => .{ character, false },
    };
    const key = map[0];
    const index = if (key < 128) std.ascii.toLower(@intCast(key)) else key;
    result[index] = true;
    result[304] = map[1];
    return result;
}

pub fn buttons(names: []const []const u8) !u16 {
    const values = .{
        .{ "fire", 0 },
        .{ "up", 4 },
        .{ "down", 5 },
        .{ "left", 6 },
        .{ "right", 7 },
    };
    var mask: u16 = 0;
    for (names) |name| {
        var found = false;
        inline for (values) |entry| {
            if (std.mem.eql(u8, name, entry[0])) {
                mask |= @as(u16, 1) << entry[1];
                found = true;
            }
        }
        if (!found) return error.UnknownButton;
    }
    return mask;
}

pub const Script = struct {
    allocator: std.mem.Allocator,
    events: std.PriorityQueue(Event, void, compare),
    disks: std.StringHashMap(Disk),
    generations: [3]u64 = .{ 0, 0, 0 },
    serial: u64 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        strings: std.mem.Allocator,
        config: Config,
        base: []const u8,
    ) !Script {
        var self: Script = .{
            .allocator = allocator,
            .events = std.PriorityQueue(Event, void, compare).init(
                allocator,
                {},
            ),
            .disks = std.StringHashMap(Disk).init(allocator),
        };
        errdefer self.deinit();

        // Resolve paths once from the operator's catalog. Runtime actions
        // select only IDs and cannot supply new host paths.
        var iterator = config.disks.map.iterator();
        while (iterator.next()) |entry| {
            const full = try std.fs.path.join(
                strings,
                &.{ base, entry.value_ptr.path },
            );
            const real = try std.fs.cwd().realpathAlloc(strings, full);
            if (!std.ascii.endsWithIgnoreCase(real, ".d64")) {
                return error.InvalidDisk;
            }
            const file = try std.fs.cwd().openFile(real, .{});
            defer file.close();
            if ((try file.stat()).kind != .file) return error.InvalidDisk;

            try self.disks.put(entry.key_ptr.*, .{
                .path = try strings.dupeZ(u8, real),
                .readonly = entry.value_ptr.readonly,
            });
        }

        if (config.actions.len > 4096) return error.TooManyActions;
        for (config.actions) |action| {
            const at = try seconds(action.at);
            try self.validate(action);
            try self.push(.{
                .at = at,
                .serial = 0,
                .value = .{ .action = action },
            });
        }
        return self;
    }

    fn validate(self: *Script, action: Action) !void {
        switch (action.op) {
            .type => {
                if (action.text.len > 4096) return error.TextTooLong;
                for (action.text) |character| _ = try textKeys(character);
            },
            .keys => {
                for (action.keys) |key| _ = try keyCode(key);
                try validateDuration(action.duration_ms);
            },
            .joystick => {
                if (action.port != 1 and action.port != 2) {
                    return error.InvalidPort;
                }
                _ = try buttons(action.buttons);
                try validateDuration(action.duration_ms);
            },
            .insert_disk => {
                const id = action.disk_id orelse return error.MissingDiskId;
                if (!self.disks.contains(id)) return error.UnknownDisk;
            },
            .snapshot => {
                const name = action.name orelse
                    return error.MissingObservationName;
                const plain_name = std.mem.eql(
                    u8,
                    std.fs.path.basename(name),
                    name,
                );
                const has_backslash = std.mem.indexOfScalar(
                    u8,
                    name,
                    '\\',
                ) != null;
                const ppm = std.mem.endsWith(u8, name, ".ppm");
                if (name.len == 0 or !plain_name or has_backslash or !ppm) {
                    return error.InvalidObservationName;
                }
            },
            else => {},
        }
    }

    fn validateDuration(milliseconds: f64) !void {
        if (milliseconds <= 0 or milliseconds > 60000) {
            return error.InvalidDuration;
        }
        _ = try seconds(milliseconds / 1000);
    }

    fn push(self: *Script, event: Event) !void {
        if (self.events.count() >= 20000) return error.EventQueueFull;

        self.serial += 1;
        var item = event;
        item.serial = self.serial;
        try self.events.add(item);
    }

    fn schedule(self: *Script, at: u64, state: State) !void {
        try self.push(.{
            .at = at,
            .serial = 0,
            .value = .{ .state = state },
        });
    }

    pub fn tick(self: *Script, now: u64, driver: anytype) !void {
        while (self.events.peek()) |next| {
            if (next.at > now) break;
            const event = self.events.remove();

            switch (event.value) {
                .state => |state| {
                    // A replacement may have invalidated this old release.
                    if (self.generations[state.lane] != state.generation) {
                        continue;
                    }
                    if (state.lane == 0) {
                        try driver.setKeys(state.keys);
                    } else {
                        driver.setPad(state.lane - 1, state.pad);
                    }
                },
                .action => |action| {
                    try driver.logAction(action.op, event.at, now);
                    try self.apply(action, now, driver);
                },
                .typing => |typing| {
                    if (typing.generation != self.generations[0]) continue;
                    try self.typeNext(typing, event.at, now, driver);
                },
            }
        }
    }

    fn apply(self: *Script, action: Action, now: u64, driver: anytype) !void {
        switch (action.op) {
            .type, .keys => {
                self.generations[0] += 1;
                const generation = self.generations[0];
                try driver.setKeys(@splat(false));

                if (action.op == .keys) {
                    var keys: [512]bool = @splat(false);
                    for (action.keys) |key| keys[try keyCode(key)] = true;
                    try driver.setKeys(keys);

                    const until = now + try seconds(action.duration_ms / 1000);
                    try self.schedule(until, .{
                        .lane = 0,
                        .generation = generation,
                    });
                } else {
                    try self.scheduleText(action.text, now, generation);
                }
            },
            .joystick => {
                // Physical C64 port 2 is libretro pad 0; port 1 is pad 1.
                const pad: u2 = @intCast(2 - action.port);
                const lane = pad + 1;
                self.generations[lane] += 1;
                driver.setPad(pad, try buttons(action.buttons));

                const until = now + try seconds(action.duration_ms / 1000);
                try self.schedule(until, .{
                    .lane = lane,
                    .generation = self.generations[lane],
                });
            },
            .release => {
                // Cancel future typing and releases as well as current input.
                for (&self.generations) |*generation| generation.* += 1;
                try driver.setKeys(@splat(false));
                driver.setPad(0, 0);
                driver.setPad(1, 0);
            },
            .insert_disk => {
                const disk = self.disks.get(action.disk_id.?).?;
                try driver.insertDisk(disk.path, disk.readonly);
            },
            .eject_disk => try driver.ejectDisk(),
            .snapshot => try driver.observe(action.name.?),
            .quit => driver.quit(),
        }
    }

    fn scheduleText(
        self: *Script,
        text: []const u8,
        now: u64,
        generation: u64,
    ) !void {
        if (text.len == 0) return;
        try self.push(.{
            .at = now,
            .serial = 0,
            .value = .{ .typing = .{
                .text = text,
                .generation = generation,
            } },
        });
    }

    fn typeNext(
        self: *Script,
        typing: Typing,
        scheduled: u64,
        now: u64,
        driver: anytype,
    ) !void {
        const keys = try textKeys(typing.text[typing.character]);
        var modifiers: [512]bool = @splat(false);
        modifiers[304] = keys[304];
        try driver.setKeys(switch (typing.phase) {
            0, 2 => modifiers,
            1 => keys,
            3 => @splat(false),
        });
        var next = typing;
        if (typing.phase == 3) {
            next.character += 1;
            next.phase = 0;
            if (next.character == typing.text.len) return;
        } else next.phase += 1;
        const delays = [_]u64{ 40_000_000, 60_000_000, 40_000_000, 20_000_000 };
        const delay = delays[typing.phase];
        // Keep normal cadence, but never catch up scans in the same frame.
        const at = if (scheduled + delay > now)
            scheduled + delay
        else
            now + delay;
        try self.push(.{
            .at = at,
            .serial = 0,
            .value = .{ .typing = next },
        });
    }

    /// Live control takes ownership once. Keep operator snapshots/quit,
    /// but discard pending scenario input and media changes permanently.
    pub fn cancelControls(self: *Script, driver: anytype) !void {
        var kept: usize = 0;
        for (self.events.items) |event| {
            const keep = switch (event.value) {
                .state, .typing => false,
                .action => |action| action.op == .snapshot or
                    action.op == .quit,
            };
            if (keep) {
                self.events.items[kept] = event;
                kept += 1;
            }
        }
        self.events.items.len = kept;
        // Filtering destroys the heap layout. Sorting restores a valid heap
        // without allocating or risking skipped items during sift operations.
        std.mem.sort(Event, self.events.items, {}, struct {
            fn less(_: void, a: Event, b: Event) bool {
                return compare({}, a, b) == .lt;
            }
        }.less);
        try self.apply(.{ .at = 0, .op = .release }, 0, driver);
    }

    pub fn deinit(self: *Script) void {
        self.events.deinit();
        self.disks.deinit();
    }
};

// Tests use the driver boundary, so scheduling needs no emulator or SDL.
const TestDriver = struct {
    keys: [512]bool = @splat(false),
    pads: [2]u16 = .{ 0, 0 },
    stopped: bool = false,

    pub fn setKeys(self: *TestDriver, keys: [512]bool) !void {
        self.keys = keys;
    }

    pub fn setPad(self: *TestDriver, pad: usize, mask: u16) void {
        self.pads[pad] = mask;
    }

    pub fn logAction(_: *TestDriver, _: Operation, _: u64, _: u64) !void {}
    pub fn insertDisk(_: *TestDriver, _: [:0]const u8, _: bool) !void {}
    pub fn ejectDisk(_: *TestDriver) !void {}
    pub fn observe(_: *TestDriver, _: []const u8) !void {}

    pub fn quit(self: *TestDriver) void {
        self.stopped = true;
    }
};

test "new actions invalidate old releases on the same lane" {
    const allocator = std.testing.allocator;
    const actions = [_]Action{
        .{ .at = 0, .op = .keys, .keys = &.{"a"}, .duration_ms = 100 },
        .{ .at = 0.05, .op = .keys, .keys = &.{"b"}, .duration_ms = 200 },
    };
    var script = try Script.init(
        allocator,
        allocator,
        .{ .actions = &actions },
        ".",
    );
    defer script.deinit();
    var driver: TestDriver = .{};

    try script.tick(0, &driver);
    try std.testing.expect(driver.keys['a']);

    try script.tick(50_000_000, &driver);
    try script.tick(100_000_000, &driver);
    try std.testing.expect(!driver.keys['a'] and driver.keys['b']);

    try script.tick(250_000_000, &driver);
    try std.testing.expect(!driver.keys['b']);
}

test "typing separates Shift from the character and release cancels it" {
    const allocator = std.testing.allocator;
    const actions = [_]Action{
        .{ .at = 0, .op = .type, .text = "\"A" },
        .{ .at = 0.15, .op = .release },
    };
    var script = try Script.init(
        allocator,
        allocator,
        .{ .actions = &actions },
        ".",
    );
    defer script.deinit();
    var driver: TestDriver = .{};

    try script.tick(0, &driver);
    try std.testing.expect(driver.keys[304] and !driver.keys['2']);

    try script.tick(40_000_000, &driver);
    try std.testing.expect(driver.keys[304] and driver.keys['2']);

    try script.tick(100_000_000, &driver);
    try std.testing.expect(driver.keys[304] and !driver.keys['2']);

    try script.tick(140_000_000, &driver);
    try std.testing.expect(!driver.keys[304]);

    try script.tick(150_000_000, &driver);
    try script.tick(300_000_000, &driver);
    try std.testing.expect(!driver.keys['a']);
}

test "stalled typing preserves scans, repeated letters, and cancellation" {
    const allocator = std.testing.allocator;
    var script = try Script.init(allocator, allocator, .{
        .actions = &.{.{ .at = 0, .op = .type, .text = "\"aa" }},
    }, ".");
    defer script.deinit();
    var driver: TestDriver = .{};

    try script.tick(0, &driver);
    try std.testing.expect(driver.keys[304] and !driver.keys['2']);
    try script.tick(200_000_000, &driver);
    try std.testing.expect(driver.keys[304] and driver.keys['2']);
    try script.tick(200_000_000, &driver);
    try std.testing.expect(driver.keys['2']);
    try script.tick(400_000_000, &driver);
    try std.testing.expect(driver.keys[304] and !driver.keys['2']);
    try script.tick(600_000_000, &driver);
    try std.testing.expectEqual(@as([512]bool, @splat(false)), driver.keys);
    try script.tick(800_000_000, &driver);
    try std.testing.expect(!driver.keys['a']);
    try script.tick(1_000_000_000, &driver);
    try std.testing.expect(driver.keys['a']);
    try script.tick(1_200_000_000, &driver);
    try std.testing.expect(!driver.keys['a']);
    try script.tick(1_400_000_000, &driver);
    try script.tick(1_600_000_000, &driver);
    try script.tick(1_800_000_000, &driver);
    try std.testing.expect(driver.keys['a']);
    try script.cancelControls(&driver);
    try script.tick(2_000_000_000, &driver);
    try std.testing.expectEqual(@as([512]bool, @splat(false)), driver.keys);
    try std.testing.expectEqual(@as(usize, 0), script.events.count());
}

test "joystick actions select physical ports and expire independently" {
    const allocator = std.testing.allocator;
    const actions = [_]Action{
        .{
            .at = 0,
            .op = .joystick,
            .port = 2,
            .buttons = &.{ "right", "fire" },
            .duration_ms = 700,
        },
        .{
            .at = 0,
            .op = .joystick,
            .port = 1,
            .buttons = &.{"left"},
            .duration_ms = 200,
        },
    };
    var script = try Script.init(
        allocator,
        allocator,
        .{ .actions = &actions },
        ".",
    );
    defer script.deinit();
    var driver: TestDriver = .{};

    try script.tick(0, &driver);
    try std.testing.expectEqual(@as(u16, 129), driver.pads[0]);
    try std.testing.expectEqual(@as(u16, 64), driver.pads[1]);

    try script.tick(200_000_000, &driver);
    try std.testing.expectEqual(@as(u16, 129), driver.pads[0]);
    try std.testing.expectEqual(@as(u16, 0), driver.pads[1]);

    try script.tick(700_000_000, &driver);
    try std.testing.expectEqual([2]u16{ 0, 0 }, driver.pads);
}

test "invalid scripts fail before native initialization" {
    const allocator = std.testing.allocator;
    const invalid = [_]Action{
        .{ .at = -1, .op = .quit },
        .{ .at = 0, .op = .snapshot, .name = "../outside.ppm" },
        .{ .at = 0, .op = .insert_disk, .disk_id = "unknown" },
        .{ .at = 0, .op = .joystick, .port = 3, .duration_ms = 100 },
        .{ .at = 0, .op = .keys, .duration_ms = std.math.inf(f64) },
    };

    for (invalid) |action| {
        var result = Script.init(
            allocator,
            allocator,
            .{ .actions = &.{action} },
            ".",
        );
        if (result) |*script| {
            script.deinit();
            return error.ExpectedValidationFailure;
        } else |_| {
            // Every listed case must be rejected; no native host is started.
        }
    }
}

test "live takeover removes script controls but retains operator captures" {
    const allocator = std.testing.allocator;
    const actions = [_]Action{
        .{ .at = 0, .op = .type, .text = "ABC" },
        .{ .at = 1, .op = .keys, .keys = &.{"a"}, .duration_ms = 100 },
        .{
            .at = 2,
            .op = .joystick,
            .buttons = &.{"fire"},
            .duration_ms = 100,
        },
        .{ .at = 5, .op = .snapshot, .name = "later.ppm" },
        .{ .at = 3, .op = .release },
        .{ .at = 4, .op = .type, .text = "DEF" },
        .{ .at = 6, .op = .quit },
    };
    var script = try Script.init(
        allocator,
        allocator,
        .{ .actions = &actions },
        ".",
    );
    defer script.deinit();
    var driver: TestDriver = .{};

    try script.tick(0, &driver);
    try script.cancelControls(&driver);
    try std.testing.expectEqual(@as(usize, 2), script.events.count());
    try script.tick(5000000000, &driver);
    try std.testing.expectEqual([_]bool{false} ** 512, driver.keys);
    try std.testing.expectEqual([2]u16{ 0, 0 }, driver.pads);
    try std.testing.expect(!driver.stopped);
    try script.tick(6000000000, &driver);
    try std.testing.expect(driver.stopped);
}

test "C64 positional text mapping and time validation" {
    const quote = try textKeys('"');
    const colon = try textKeys(':');
    const bracket = try textKeys('[');
    const equals = try textKeys('=');

    try std.testing.expect(quote[304] and quote['2']);
    try std.testing.expect(colon[';'] and !colon[304]);
    try std.testing.expect(bracket[304] and bracket[';']);
    try std.testing.expect(equals['\\'] and !equals[304]);
    try std.testing.expect((try textKeys('A'))['a']);
    try std.testing.expectError(error.UnknownKey, textKeys(255));

    try std.testing.expectError(
        error.InvalidTime,
        seconds(std.math.nan(f64)),
    );
    try std.testing.expectEqual(
        @as(u16, 129),
        try buttons(&.{ "right", "fire" }),
    );
}
