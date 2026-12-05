const std = @import("std");

pub const Info = struct { id: []const u8, label: []const u8 };
const Entry = struct { path: [:0]const u8 };

/// Scan and prepare copies before emulation starts. Runtime insertion never
/// scans directories, copies images, or accepts a client-supplied host path.
pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    infos: std.ArrayList(Info) = .empty,
    entries: std.ArrayList(Entry) = .empty,
    lock: ?std.fs.File = null,

    pub fn init(
        allocator: std.mem.Allocator,
        source_path: ?[]const u8,
        state_path: []const u8,
    ) !Catalog {
        var self: Catalog = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        errdefer self.deinit();
        const source = source_path orelse return self;
        const strings = self.arena.allocator();
        var originals = try std.fs.cwd().openDir(source, .{ .iterate = true });
        defer originals.close();
        var working = try std.fs.cwd().makeOpenPath(state_path, .{});
        defer working.close();
        const root = try originals.realpathAlloc(strings, ".");
        const state = try working.realpathAlloc(strings, ".");
        if (within(root, state) or within(state, root)) {
            return error.OverlappingDiskDirectories;
        }

        // Lock the working collection for the entire core lifetime. An
        // advisory lock prevents two cooperative hosts writing one image.
        const lock = try working.createFile(".lock", .{
            .truncate = false,
            .mode = 0o600,
        });
        self.lock = lock;
        if (!try lock.tryLock(.exclusive)) return error.DiskStateInUse;

        var walker = try originals.walk(allocator);
        defer walker.deinit();
        while (try walker.next()) |entry| {
            // Never follow symlink files or symlink directories.
            if (entry.kind != .file) continue;
            if (!std.ascii.endsWithIgnoreCase(entry.path, ".d64")) continue;
            if (self.infos.items.len == 128) return error.TooManyDisks;
            if (entry.path.len > 256 or !std.unicode.utf8ValidateSlice(
                entry.path,
            )) return error.InvalidDiskLabel;
            for (entry.path) |byte| {
                if (byte < 32 or byte == 127) return error.InvalidDiskLabel;
            }
            const bytes = try originals.readFileAlloc(
                allocator,
                entry.path,
                1024 * 1024,
            );
            defer allocator.free(bytes);
            if (!validSize(bytes.len)) return error.InvalidDiskSize;

            const id = try strings.dupe(u8, &digest(entry.path));
            // Include original contents in the copy key. Replacing a source
            // image creates a new copy, never overwriting an old saved disk.
            var hash = std.crypto.hash.sha2.Sha256.init(.{});
            hash.update(entry.path);
            hash.update(&.{0});
            hash.update(bytes);
            const key = std.fmt.bytesToHex(hash.finalResult(), .lower);
            const filename = try std.fmt.allocPrint(strings, "{s}.d64", .{
                key,
            });
            var link_buffer: [4096]u8 = undefined;
            if (working.readLink(filename, &link_buffer)) |_| {
                return error.UnsafeWorkingDisk;
            } else |err| {
                if (err != error.NotLink and err != error.FileNotFound) {
                    return err;
                }
            }
            if (working.statFile(filename)) |stat| {
                if (stat.kind != .file or stat.size != bytes.len) {
                    return error.UnsafeWorkingDisk;
                }
            } else |err| switch (err) {
                error.FileNotFound => try createCopy(working, filename, bytes),
                else => return err,
            }
            const full = try std.fs.path.join(strings, &.{ state, filename });
            try self.infos.append(strings, .{
                .id = id,
                .label = try strings.dupe(u8, entry.path),
            });
            try self.entries.append(strings, .{
                .path = try strings.dupeZ(u8, full),
            });
        }
        return self;
    }

    pub fn find(self: *const Catalog, id: []const u8) !usize {
        for (self.infos.items, 0..) |info, i| {
            if (std.mem.eql(u8, info.id, id)) return i;
        }
        return error.UnknownDisk;
    }

    pub fn path(self: *const Catalog, index: usize) [:0]const u8 {
        return self.entries.items[index].path;
    }

    pub fn deinit(self: *Catalog) void {
        if (self.lock) |lock| lock.close();
        self.arena.deinit();
    }
};

test "catalog protects originals, preserves saves, and locks working copies" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.makePath("originals/nested");
    const root = try temporary.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const originals = try std.fs.path.join(allocator, &.{ root, "originals" });
    defer allocator.free(originals);
    const state = try std.fs.path.join(allocator, &.{ root, "working" });
    defer allocator.free(state);
    const bytes = try allocator.alloc(u8, 174848);
    defer allocator.free(bytes);
    @memset(bytes, 0);
    try temporary.dir.writeFile(.{
        .sub_path = "originals/nested/game.D64",
        .data = bytes,
    });
    try temporary.dir.symLink("nested/game.D64", "originals/link.d64", .{});

    var first = try Catalog.init(allocator, originals, state);
    var closed = false;
    defer if (!closed) first.deinit();
    try std.testing.expectEqual(@as(usize, 1), first.infos.items.len);
    try std.testing.expectEqualStrings(
        "nested/game.D64",
        first.infos.items[0].label,
    );
    const id = try allocator.dupe(u8, first.infos.items[0].id);
    defer allocator.free(id);
    const copy_path = try allocator.dupe(u8, first.path(0));
    defer allocator.free(copy_path);
    try std.testing.expectError(
        error.DiskStateInUse,
        Catalog.init(allocator, originals, state),
    );
    const saved = try std.fs.cwd().openFile(copy_path, .{
        .mode = .read_write,
    });
    try saved.writeAll("SAVED");
    saved.close();
    first.deinit();
    closed = true;

    var second = try Catalog.init(allocator, originals, state);
    defer second.deinit();
    try std.testing.expectEqualStrings(id, second.infos.items[0].id);
    const persisted = try std.fs.cwd().readFileAlloc(
        allocator,
        second.path(0),
        1024 * 1024,
    );
    defer allocator.free(persisted);
    try std.testing.expectEqualStrings("SAVED", persisted[0..5]);
    const source_bytes = try temporary.dir.readFileAlloc(
        allocator,
        "originals/nested/game.D64",
        1024 * 1024,
    );
    defer allocator.free(source_bytes);
    try std.testing.expectEqualSlices(u8, bytes, source_bytes);
}

fn within(parent: []const u8, child: []const u8) bool {
    if (std.mem.eql(u8, parent, child)) return true;
    return std.mem.startsWith(u8, child, parent) and
        (std.mem.eql(u8, parent, "/") or child[parent.len] == '/');
}

fn digest(bytes: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

fn validSize(length: usize) bool {
    return switch (length) {
        174848, 175531, 196608, 197376, 205312, 206114 => true,
        else => false,
    };
}

fn createCopy(
    directory: std.fs.Dir,
    name: []const u8,
    bytes: []const u8,
) !void {
    var nonce: [8]u8 = undefined;
    std.crypto.random.bytes(&nonce);
    var buffer: [32]u8 = undefined;
    const temporary = try std.fmt.bufPrint(&buffer, ".{s}.tmp", .{
        std.fmt.bytesToHex(nonce, .lower),
    });
    const file = try directory.createFile(temporary, .{
        .exclusive = true,
        .mode = 0o600,
    });
    defer file.close();
    defer directory.deleteFile(temporary) catch {};
    try file.writeAll(bytes);
    try file.sync();
    // The collection lock excludes another host's competing publication.
    try directory.rename(temporary, name);
}
