const std = @import("std");

pub const max_ms = @import("history.zig").max_ms;

/// An owned, chronological stereo PCM window, independent of the live ring.
pub const Clip = struct {
    samples: []i16 = &.{},
    sample_rate: u32 = 0,
    end_ns: u64 = 0,

    pub fn deinit(self: *Clip, allocator: std.mem.Allocator) void {
        allocator.free(self.samples);
        self.* = .{};
    }

    pub fn durationNs(self: Clip) u64 {
        if (self.sample_rate == 0) return 0;
        return self.samples.len / 2 * std.time.ns_per_s / self.sample_rate;
    }

    pub fn startNs(self: Clip) u64 {
        return self.end_ns -| self.durationNs();
    }

    /// Encode on a worker, not inside the native audio callback.
    pub fn wav(self: Clip, allocator: std.mem.Allocator) ![]u8 {
        const bytes = try allocator.alloc(u8, 44 + self.samples.len * 2);
        @memcpy(bytes[0..4], "RIFF");
        put32(bytes[4..8], @intCast(bytes.len - 8));
        @memcpy(bytes[8..16], "WAVEfmt ");
        put32(bytes[16..20], 16);
        std.mem.writeInt(u16, bytes[20..22], 1, .little);
        std.mem.writeInt(u16, bytes[22..24], 2, .little);
        put32(bytes[24..28], self.sample_rate);
        put32(bytes[28..32], self.sample_rate * 4);
        std.mem.writeInt(u16, bytes[32..34], 4, .little);
        std.mem.writeInt(u16, bytes[34..36], 16, .little);
        @memcpy(bytes[36..40], "data");
        put32(bytes[40..44], @intCast(bytes.len - 44));

        for (self.samples, 0..) |sample, i| {
            const offset = 44 + i * 2;
            std.mem.writeInt(i16, bytes[offset..][0..2], sample, .little);
        }
        return bytes;
    }
};

fn put32(bytes: *[4]u8, value: u32) void {
    std.mem.writeInt(u32, bytes, value, .little);
}

/// Only the emulation thread accesses this ring. Playback never consumes it.
pub const Audio = struct {
    samples: []i16 = &.{},
    sample_rate: u32 = 0,
    next: usize = 0,
    count: usize = 0,
    end_ns: u64 = 0,

    pub fn configure(
        self: *Audio,
        allocator: std.mem.Allocator,
        rate: f64,
    ) !void {
        if (!std.math.isFinite(rate) or rate < 8000 or rate > 192000 or
            @floor(rate) != rate) return error.InvalidSampleRate;
        const integer: u32 = @intFromFloat(rate);
        if (integer == self.sample_rate) return;

        // Rate changes discard old samples rather than mixing time bases.
        const length = @as(usize, integer) * max_ms / 1000 * 2;
        const samples = try allocator.alloc(i16, length);
        allocator.free(self.samples);
        self.* = .{ .samples = samples, .sample_rate = integer };
    }

    pub fn deinit(self: *Audio, allocator: std.mem.Allocator) void {
        allocator.free(self.samples);
        self.* = .{};
    }

    pub fn append(self: *Audio, input: []const i16, end_ns: u64) void {
        std.debug.assert(input.len % 2 == 0);
        if (self.samples.len == 0 or input.len == 0) return;

        // Large callbacks keep only their newest samples. Two bulk copies
        // handle ring wrapping without a per-sample callback-time loop.
        const kept = @min(input.len, self.samples.len);
        const tail = input[input.len - kept ..];
        const first = @min(kept, self.samples.len - self.next);
        @memcpy(self.samples[self.next..][0..first], tail[0..first]);
        @memcpy(self.samples[0 .. kept - first], tail[first..]);
        self.next = (self.next + kept) % self.samples.len;
        self.count = @min(self.count + kept, self.samples.len);
        self.end_ns = end_ns;
    }

    /// Select generated samples inside one shared host-clock interval.
    /// Missing early samples remain missing; never pad or invent sound.
    pub fn window(
        self: Audio,
        allocator: std.mem.Allocator,
        start_ns: u64,
        end_ns: u64,
    ) !Clip {
        if (end_ns <= start_ns) return error.InvalidAudioWindow;
        if (self.count == 0) return error.NoAudioSamples;
        const skip_ns = self.end_ns -| end_ns;
        const skip_wanted = (skip_ns * self.sample_rate +
            std.time.ns_per_s - 1) / std.time.ns_per_s;
        const skip_frames = @min(self.count / 2, skip_wanted);
        const clip_end = self.end_ns -|
            (skip_frames * std.time.ns_per_s / self.sample_rate);
        const wanted_frames = (clip_end -| start_ns) * self.sample_rate /
            std.time.ns_per_s;
        const length = @min(self.count / 2 - skip_frames, wanted_frames) * 2;
        if (length == 0) return error.NoAudioSamples;
        const samples = try allocator.alloc(i16, length);
        const start = (self.next + self.samples.len - skip_frames * 2 -
            length) % self.samples.len;
        const first = @min(length, self.samples.len - start);
        @memcpy(samples[0..first], self.samples[start..][0..first]);
        @memcpy(samples[first..], self.samples[0 .. length - first]);
        return .{
            .samples = samples,
            .sample_rate = self.sample_rate,
            .end_ns = clip_end,
        };
    }

    pub fn snapshot(
        self: Audio,
        allocator: std.mem.Allocator,
        milliseconds: u32,
    ) !Clip {
        if (milliseconds == 0 or milliseconds > max_ms) {
            return error.InvalidAudioWindow;
        }
        if (self.count == 0) return error.NoAudioSamples;
        const wanted = @as(usize, self.sample_rate) * milliseconds / 1000 * 2;
        const length = @min(wanted, self.count);
        const samples = try allocator.alloc(i16, length);
        const start = (self.next + self.samples.len - length) %
            self.samples.len;
        const first = @min(length, self.samples.len - start);
        @memcpy(samples[0..first], self.samples[start..][0..first]);
        @memcpy(samples[first..], self.samples[0 .. length - first]);

        return .{
            .samples = samples,
            .sample_rate = self.sample_rate,
            .end_ns = self.end_ns,
        };
    }
};

test "highest accepted audio rate allocates a complete stereo ring" {
    const allocator = std.testing.allocator;
    var ring: Audio = .{};
    defer ring.deinit(allocator);
    try ring.configure(allocator, 192000);
    try std.testing.expectEqual(@as(u32, 192000), ring.sample_rate);
    try std.testing.expectEqual(@as(usize, 192000 * 30 * 2), ring.samples.len);
    try std.testing.expectError(
        error.InvalidSampleRate,
        ring.configure(allocator, 192001),
    );
    ring.append(&.{ 1, -2 }, std.time.ns_per_s);
    var clip = try ring.snapshot(allocator, max_ms);
    defer clip.deinit(allocator);
    try std.testing.expectEqualSlices(i16, &.{ 1, -2 }, clip.samples);
}

test "audio wraps, truncates early windows, owns copies, and encodes WAV" {
    const allocator = std.testing.allocator;
    var ring: Audio = .{};
    defer ring.deinit(allocator);
    try ring.configure(allocator, 8000);

    try std.testing.expectError(
        error.NoAudioSamples,
        ring.snapshot(allocator, 1000),
    );
    ring.append(&.{ -32768, 32767, 1, -2 }, std.time.ns_per_s);
    var early = try ring.snapshot(allocator, 3000);
    defer early.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 4), early.samples.len);
    try std.testing.expectEqual(@as(u64, 250000), early.durationNs());

    const bytes = try early.wav(allocator);
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings("RIFF", bytes[0..4]);
    try std.testing.expectEqualStrings("WAVEfmt ", bytes[8..16]);
    try std.testing.expectEqual(@as(u8, 0x80), bytes[45]);
    try std.testing.expectEqual(@as(u8, 0x7f), bytes[47]);

    // Force wrap and an oversized callback, then request the newest 1 ms.
    const large = try allocator.alloc(i16, ring.samples.len + 8);
    defer allocator.free(large);
    for (large, 0..) |*sample, i| sample.* = @intCast(i % 32000);
    ring.append(large, 2 * std.time.ns_per_s);
    var recent = try ring.snapshot(allocator, 1);
    defer recent.deinit(allocator);

    try std.testing.expectEqualSlices(
        i16,
        large[large.len - 16 ..],
        recent.samples,
    );
    try std.testing.expectEqual(@as(i16, -32768), early.samples[0]);
    try std.testing.expectEqual(ring.samples.len, ring.count);

    // A shared interval may end before the newest generated PCM batch.
    var aligned = try ring.window(
        allocator,
        2 * std.time.ns_per_s - 2 * std.time.ns_per_ms,
        2 * std.time.ns_per_s - std.time.ns_per_ms,
    );
    defer aligned.deinit(allocator);
    try std.testing.expectEqualSlices(
        i16,
        large[large.len - 32 .. large.len - 16],
        aligned.samples,
    );
    try std.testing.expectEqual(
        2 * std.time.ns_per_s - std.time.ns_per_ms,
        aligned.end_ns,
    );

    try ring.configure(allocator, 48000);
    try std.testing.expectEqual(@as(usize, 0), ring.count);
    try std.testing.expectError(
        error.InvalidSampleRate,
        ring.configure(allocator, std.math.nan(f64)),
    );
    try std.testing.expectError(
        error.InvalidAudioWindow,
        ring.snapshot(allocator, max_ms + 1),
    );
}
