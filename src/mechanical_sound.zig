const std = @import("std");

// Four activation transients, then four release transients per bank.
// Banks are provisioned separately with their own recording licenses.
pub const keyboard_path = "assets/sounds/keyboard.wav";
pub const joystick_path = "assets/sounds/joystick.wav";
pub const power_path = "assets/sounds/power.wav";
pub const sample_rate = 44100;
pub const take_frames = 2048;
const takes = 8;
const sample_count = takes * take_frames;
const bank_bytes = 44 + sample_count * 2;
const Voice = struct {
    active: bool = false,
    take: usize = 0,
    position: f32 = 0,
    speed: f32 = 1,
    gain: f32 = 1,
    pan: f32 = 0,
    serial: u64 = 0,
};

/// Emulation-thread-only acoustic layer. No core calls, allocation, file
/// access, or worker locks occur during transitions or PCM mixing.
pub const Player = struct {
    samples: []i16 = &.{},
    voices: [32]Voice = @splat(.{}),
    random: u32 = 0x64c0ffee,
    serial: u64 = 0,
    last: [2]usize = .{ 3, 3 },
    rate: u32 = 0,

    pub fn load(
        self: *Player,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !void {
        const fd = try std.posix.open(path, .{
            .ACCMODE = .RDONLY,
            .NOFOLLOW = true,
            .NONBLOCK = true,
        }, 0);
        const file: std.fs.File = .{ .handle = fd };
        defer file.close();
        const info = try file.stat();
        if (info.kind != .file or info.size != bank_bytes) {
            return error.InvalidPlayer;
        }
        var bytes: [bank_bytes]u8 = undefined;
        var reader = file.reader(&.{});
        try reader.interface.readSliceAll(&bytes);
        // Accept only the canonical mono PCM16 bank emitted by our script,
        // not arbitrary codecs/chunk layouts or external decoder plugins.
        if (!std.mem.eql(u8, bytes[0..4], "RIFF") or
            !std.mem.eql(u8, bytes[8..16], "WAVEfmt ") or
            !std.mem.eql(u8, bytes[36..40], "data") or
            u32le(&bytes, 4) != bank_bytes - 8 or
            u32le(&bytes, 16) != 16 or
            u16le(&bytes, 20) != 1 or u16le(&bytes, 22) != 1 or
            u32le(&bytes, 24) != sample_rate or
            u32le(&bytes, 28) != sample_rate * 2 or
            u16le(&bytes, 32) != 2 or u16le(&bytes, 34) != 16 or
            u32le(&bytes, 40) != sample_count * 2)
        {
            return error.InvalidPlayer;
        }
        const samples = try allocator.alloc(i16, sample_count);
        for (samples, 0..) |*sample, i| {
            sample.* = std.mem.readInt(
                i16,
                bytes[44 + i * 2 ..][0..2],
                .little,
            );
        }
        allocator.free(self.samples);
        self.samples = samples;
        self.clear();
    }

    pub fn deinit(self: *Player, allocator: std.mem.Allocator) void {
        allocator.free(self.samples);
        self.* = .{};
    }

    pub fn clear(self: *Player) void {
        self.voices = @splat(.{});
        self.rate = 0;
    }

    pub fn transition(
        self: *Player,
        previous: [512]bool,
        desired: [512]bool,
    ) void {
        if (self.samples.len == 0) return;
        for (previous, desired, 0..) |was, now, key| {
            if (was != now) self.strike(key, now, true);
        }
    }

    pub fn contact(self: *Player, down: bool, large: bool) void {
        if (self.samples.len != 0) {
            self.strike(if (large) 13 else 0, down, false);
        }
    }

    fn next(self: *Player) u32 {
        var value = self.random;
        value ^= value << 13;
        value ^= value >> 17;
        value ^= value << 5;
        self.random = value;
        return value;
    }

    fn strike(self: *Player, key: usize, down: bool, keyboard: bool) void {
        const bank: usize = if (down) 0 else 1;
        // The first keyboard pair is the operator-identified spacebar at
        // 25.9191/26.0129 seconds. Other keys alternate among pairs 1–3;
        // Space must not disturb their no-consecutive-repeat history.
        // Contact banks retain their original four-take selection.
        const take = if (keyboard)
            if (key == 32) 0 else (self.last[bank] + self.next() % 2) % 3 + 1
        else
            (self.last[bank] + 1 + self.next() % 3) % 4;
        if (!keyboard or key != 32) self.last[bank] = take;
        // Bounded voices overlap chords naturally; a burst beyond the
        // budget replaces the oldest tail.
        var slot: usize = 0;
        for (self.voices, 0..) |voice, i| {
            if (!voice.active) {
                slot = i;
                break;
            }
            if (voice.serial < self.voices[slot].serial) slot = i;
        }
        const jitter = @as(f32, @floatFromInt(self.next() % 1001)) / 1000;
        const large = key == 32 or key == 13;
        const wide = key == 8 or key == 127 or key >= 300;
        const pitch: f32 = if (large) 0.88 else if (wide) 0.95 else 1;
        const gain: f32 = if (large) 1.18 else if (wide) 1.04 else 0.95;
        // Subtle left/right placement, not exaggerated hard stereo panning.
        const pan = keyPan(key);
        self.serial += 1;
        self.voices[slot] = .{
            .active = true,
            .take = take + bank * 4,
            .speed = pitch * (0.985 + jitter * 0.03),
            .gain = gain * (0.9 + jitter * 0.2),
            .pan = pan,
            .serial = self.serial,
        };
    }

    pub fn mix(self: *Player, stereo: []i16, rate: u32) void {
        std.debug.assert(stereo.len % 2 == 0);
        if (self.samples.len == 0 or rate == 0) return;
        if (self.rate != 0 and self.rate != rate) self.clear();
        self.rate = rate;
        var sounding = false;
        for (self.voices) |voice| sounding = sounding or voice.active;
        if (!sounding) return;
        const ratio = @as(f32, sample_rate) /
            @as(f32, @floatFromInt(rate));
        var frame: usize = 0;
        while (frame < stereo.len) : (frame += 2) {
            var left: f32 = 0;
            var right: f32 = 0;
            for (&self.voices) |*voice| {
                if (!voice.active) continue;
                const index: usize = @intFromFloat(voice.position);
                if (index >= take_frames - 1) {
                    voice.active = false;
                    continue;
                }
                const offset = voice.take * take_frames + index;
                const a: f32 = @floatFromInt(self.samples[offset]);
                const b: f32 = @floatFromInt(self.samples[offset + 1]);
                const integral: f32 = @floatFromInt(index);
                const fraction = voice.position - integral;
                const value = (a + (b - a) * fraction) * voice.gain;
                left += value * (1 - voice.pan);
                right += value * (1 + voice.pan);
                voice.position += ratio * voice.speed;
            }
            stereo[frame] = mixed(stereo[frame], left);
            stereo[frame + 1] = mixed(stereo[frame + 1], right);
        }
    }
};

fn keyPan(key: usize) f32 {
    if (key > 255) return 0;
    for ([_][]const u8{ "qwertyuiop", "asdfghjkl", "zxcvbnm" }) |row| {
        if (std.mem.indexOfScalar(u8, row, @intCast(key))) |column| {
            const position: f32 = @floatFromInt(column);
            const middle = @as(f32, @floatFromInt(row.len - 1)) / 2;
            return (position - middle) * 0.025;
        }
    }
    return if (key == 13) 0.12 else 0;
}

fn mixed(sid: i16, keyboard: f32) i16 {
    // Leave the SID bit-exact when no acoustic voice is contributing. Use
    // wider accumulation and saturate rather than wrapping at loud peaks.
    if (keyboard == 0) return sid;
    const value = @as(f32, @floatFromInt(sid)) + keyboard;
    return @intFromFloat(@round(std.math.clamp(value, -32768, 32767)));
}

fn u16le(bytes: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, bytes[offset..][0..2], .little);
}

fn u32le(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

test "key edges, overlapping tails, held silence, mixing, and clearing" {
    var bank: [sample_count]i16 = @splat(3000);
    var sound: Player = .{ .samples = &bank };
    var keys: [512]bool = @splat(false);
    const neutral = keys;
    keys['a'] = true;
    sound.transition(neutral, keys);
    const press = sound.serial;
    sound.transition(keys, keys);
    try std.testing.expectEqual(press, sound.serial);

    var pcm: [4096]i16 = @splat(0);
    sound.mix(&pcm, 48000);
    try std.testing.expect(pcm[0] != 0);
    keys['b'] = true;
    sound.transition(neutral, keys);
    try std.testing.expectEqual(press + 2, sound.serial);
    sound.transition(keys, neutral);
    try std.testing.expectEqual(press + 4, sound.serial);

    for (0..4) |_| sound.mix(&pcm, 48000);
    @memset(&pcm, 123);
    sound.mix(&pcm, 48000);
    try std.testing.expectEqual(@as(i16, 123), pcm[0]);
    try std.testing.expectEqual(@as(i16, 32767), mixed(32000, 3000));
    try std.testing.expectEqual(@as(i16, -32768), mixed(-32000, -3000));

    sound.transition(neutral, keys);
    sound.clear();
    @memset(&pcm, 0);
    sound.mix(&pcm, 44100);
    try std.testing.expectEqual(@as(i16, 0), pcm[0]);

    // Pathological contact bursts stay bounded and reuse fixed voices.
    for (0..100) |i| sound.contact(i % 2 == 0, false);
    var active_count: usize = 0;
    for (sound.voices) |voice| {
        if (voice.active) active_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 32), active_count);
}

test "Space owns the first keyboard pair without changing contact banks" {
    var bank: [sample_count]i16 = undefined;
    for (0..takes) |take| {
        const value = @as(i16, @intCast(take + 1)) * 1000;
        @memset(bank[take * take_frames ..][0..take_frames], value);
    }
    var sound: Player = .{ .samples = &bank };
    const neutral: [512]bool = @splat(false);
    var last: [2]usize = .{ 3, 3 };

    for (0..16) |_| {
        for ([_]usize{ 'a', 32, 'b', 32, 13 }) |key| {
            var keys = neutral;
            keys[key] = true;
            for (0..2) |edge| {
                sound.clear();
                if (edge == 0) {
                    sound.transition(neutral, keys);
                } else sound.transition(keys, neutral);
                const take = sound.voices[0].take;
                if (key == 32) {
                    try std.testing.expectEqual(edge * 4, take);
                } else {
                    const choice = take - edge * 4;
                    try std.testing.expect(choice >= 1 and choice <= 3);
                    try std.testing.expect(choice != last[edge]);
                    last[edge] = choice;
                }

                // Selected samples enter the next PCM, including releases.
                var pcm: [2]i16 = .{ 0, 0 };
                const sample: f32 = @floatFromInt((take + 1) * 1000);
                const voice = sound.voices[0];
                sound.mix(&pcm, sample_rate);
                try std.testing.expectEqual(
                    mixed(0, sample * voice.gain * (1 - voice.pan)),
                    pcm[0],
                );
                const serial = sound.serial;
                sound.transition(keys, keys);
                try std.testing.expectEqual(serial, sound.serial);
            }
        }
    }

    // Joystick/power contacts keep the original PRNG draws and all takes.
    var contact: Player = .{ .samples = &bank };
    var reference: Player = .{};
    var previous: [2]usize = .{ 3, 3 };
    for (0..32) |i| {
        const edge = i % 2;
        const expected = (previous[edge] + 1 + reference.next() % 3) % 4;
        previous[edge] = expected;
        _ = reference.next(); // The existing gain/pitch draw.
        contact.clear();
        contact.contact(edge == 0, i % 3 == 0);
        try std.testing.expectEqual(
            expected + edge * 4,
            contact.voices[0].take,
        );
        try std.testing.expectEqual(reference.random, contact.random);
    }
}
