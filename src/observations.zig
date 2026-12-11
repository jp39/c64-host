const std = @import("std");
const Frame = @import("frame.zig").Frame;

const Job = struct { frame: Frame, path: []u8 };

/// A bounded worker owns image output and never calls into the core.
pub const Observations = struct {
    allocator: std.mem.Allocator,
    mutex: std.Thread.Mutex = .{},
    ready: std.Thread.Condition = .{},
    jobs: std.ArrayList(Job) = .empty,
    thread: ?std.Thread = null,
    closing: bool = false,
    failed: bool = false,
    completed: u64 = 0,

    pub fn start(self: *Observations) !void {
        self.thread = try std.Thread.spawn(.{}, work, .{self});
    }

    pub fn submit(
        self: *Observations,
        frame: Frame,
        path: []const u8,
    ) !void {
        if (frame.pixels.len == 0) return error.NoVideoFrame;
        if (!self.mutex.tryLock()) return error.ObservationBusy;
        defer self.mutex.unlock();

        // Bound pending copies so a slow disk cannot grow memory indefinitely.
        if (self.jobs.items.len >= 4) return error.ObservationQueueFull;

        var copy = try frame.clone(self.allocator);
        errdefer copy.deinit(self.allocator);

        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);

        try self.jobs.append(self.allocator, .{
            .frame = copy,
            .path = owned_path,
        });
        self.ready.signal();
    }

    fn work(self: *Observations) void {
        while (true) {
            self.mutex.lock();
            while (self.jobs.items.len == 0 and !self.closing) {
                self.ready.wait(&self.mutex);
            }

            // Closing drains existing jobs before the worker exits.
            if (self.jobs.items.len == 0) {
                self.mutex.unlock();
                return;
            }

            var job = self.jobs.orderedRemove(0);
            self.mutex.unlock();

            // File output happens outside the queue lock and emulation thread.
            job.frame.writePpm(self.allocator, job.path) catch |err| {
                std.log.err("Observation {s}: {s}", .{
                    job.path,
                    @errorName(err),
                });
                self.failed = true; // Read only by main after join.
            };

            job.frame.deinit(self.allocator);
            self.allocator.free(job.path);
            self.completed += 1;
        }
    }

    /// Drain pending work; call only after the emulation loop stops.
    pub fn finish(self: *Observations) void {
        self.mutex.lock();
        self.closing = true;
        self.ready.signal();
        self.mutex.unlock();

        if (self.thread) |thread| thread.join();
        self.thread = null;
    }

    pub fn deinit(self: *Observations) void {
        self.finish();
        self.jobs.deinit(self.allocator);
    }
};

test "observation submission rejects a busy worker without waiting" {
    const allocator = std.testing.allocator;
    var writer: Observations = .{ .allocator = allocator };
    defer writer.deinit();
    var frame: Frame = .{};
    defer frame.deinit(allocator);
    try frame.update(allocator, &.{ 0, 0, 255, 0 }, 1, 1, 4, 1, 0);

    {
        writer.mutex.lock();
        defer writer.mutex.unlock();
        try std.testing.expectError(
            error.ObservationBusy,
            writer.submit(frame, "unused.ppm"),
        );
        try std.testing.expectEqual(@as(usize, 0), writer.jobs.items.len);
    }
}

test "observation worker owns pixels and drains output on shutdown" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const path = try temporary.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const output = try std.fs.path.join(allocator, &.{ path, "frame.ppm" });
    defer allocator.free(output);
    var writer: Observations = .{ .allocator = allocator };
    defer writer.deinit();

    var frame: Frame = .{};
    defer frame.deinit(allocator);
    try frame.update(allocator, &.{ 0, 0, 255, 0 }, 1, 1, 4, 1, 0);

    // Reject invalid jobs before any file is opened by the worker.
    const empty: Frame = .{};
    try std.testing.expectError(
        error.NoVideoFrame,
        writer.submit(empty, "unused.ppm"),
    );

    try writer.submit(frame, output);
    try writer.start();
    // Reusing the source must not change the worker's owned red pixel.
    try frame.update(allocator, &.{ 255, 0, 0, 0 }, 1, 1, 4, 1, 1);

    writer.finish();

    try std.testing.expect(!writer.failed);
    try std.testing.expectEqual(@as(u64, 1), writer.completed);
    const bytes = try temporary.dir.readFileAlloc(
        allocator,
        "frame.ppm",
        64,
    );
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings("P6\n1 1\n255\n\xff\x00\x00", bytes);
}
