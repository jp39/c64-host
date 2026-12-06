const std = @import("std");

pub const Info = struct {
    id: []const u8,
    label: []const u8,
    readonly: bool,
};
const Entry = struct { path: [:0]const u8 };

/// Mount catalog images directly. Only storage/ is writable; every other
/// location is software, protected regardless of the model's insert flag.
/// Scan/validate before emulation; runtime commands accept only catalog IDs.
pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    infos: std.ArrayList(Info) = .empty,
    entries: std.ArrayList(Entry) = .empty,
    lock: ?std.fs.File = null,

    pub fn init(
        allocator: std.mem.Allocator,
        collection_path: ?[]const u8,
    ) !Catalog {
        var self: Catalog = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        errdefer self.deinit();
        const collection = collection_path orelse return self;
        const strings = self.arena.allocator();
        var directory = try std.fs.cwd().openDir(collection, .{
            .iterate = true,
        });
        defer directory.close();
        const root = try directory.realpathAlloc(strings, ".");

        // One cooperative host owns the collection until VICE has stopped.
        // Refuse a symlink or device at the lock path, and never truncate it.
        const fd = try std.posix.openat(directory.fd, ".lock", .{
            .ACCMODE = .RDWR,
            .CREAT = true,
            .NOFOLLOW = true,
            .NONBLOCK = true,
        }, 0o600);
        const lock: std.fs.File = .{ .handle = fd };
        self.lock = lock;
        if ((try lock.stat()).kind != .file) return error.UnsafeDiskLock;
        if (!try lock.tryLock(.exclusive)) return error.DiskCollectionInUse;

        var walker = try directory.walk(allocator);
        defer walker.deinit();
        while (try walker.next()) |entry| {
            // Do not follow symlink files/directories. Writable hard links
            // could alias a protected software image, so reject them too.
            if (entry.kind != .file) continue;
            if (!std.ascii.endsWithIgnoreCase(entry.path, ".d64")) continue;
            if (self.infos.items.len == 128) return error.TooManyDisks;
            if (entry.path.len > 256 or !std.unicode.utf8ValidateSlice(
                entry.path,
            )) return error.InvalidDiskLabel;
            for (entry.path) |byte| {
                if (byte < 32 or byte == 127) return error.InvalidDiskLabel;
            }
            const disk_fd = try std.posix.openat(directory.fd, entry.path, .{
                .ACCMODE = .RDONLY,
                .NOFOLLOW = true,
                .NONBLOCK = true,
            }, 0);
            const disk: std.fs.File = .{ .handle = disk_fd };
            defer disk.close();
            const info = try disk.stat();
            if (info.kind != .file) return error.UnsafeDiskImage;
            if (!validSize(info.size)) return error.InvalidDiskSize;
            if ((try std.posix.fstat(disk_fd)).nlink != 1) {
                return error.UnsafeDiskImage;
            }

            const full = try std.fs.path.join(strings, &.{ root, entry.path });
            try self.infos.append(strings, .{
                .id = try strings.dupe(u8, &digest(entry.path)),
                .label = try strings.dupe(u8, entry.path),
                .readonly = !std.mem.startsWith(u8, entry.path, "storage/"),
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

    pub fn readonly(self: *const Catalog, index: usize, requested: bool) bool {
        return self.infos.items[index].readonly or requested;
    }

    pub fn deinit(self: *Catalog) void {
        if (self.lock) |lock| lock.close();
        self.arena.deinit();
    }
};

test "direct disk persistence, forced software protection, and locking" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.makePath("disks/software");
    try temporary.dir.makePath("disks/storage");
    try temporary.dir.makePath("disks/storage-other");
    const root = try temporary.dir.realpathAlloc(allocator, "disks");
    defer allocator.free(root);
    const bytes = try allocator.alloc(u8, 174848);
    defer allocator.free(bytes);
    @memset(bytes, 0);
    for ([_][]const u8{
        "software/game.D64", "storage/work.d64", "storage-other/safe.d64",
    }) |name| {
        const path = try std.fs.path.join(allocator, &.{ "disks", name });
        defer allocator.free(path);
        try temporary.dir.writeFile(.{ .sub_path = path, .data = bytes });
    }
    try temporary.dir.symLink("software/game.D64", "disks/link.d64", .{});
    try temporary.dir.symLink("software", "disks/linked-dir", .{});

    var first = try Catalog.init(allocator, root);
    var closed = false;
    defer if (!closed) first.deinit();
    try std.testing.expectEqual(@as(usize, 3), first.infos.items.len);
    const work = try first.find(&digest("storage/work.d64"));
    const game = try first.find(&digest("software/game.D64"));
    const other = try first.find(&digest("storage-other/safe.d64"));
    try std.testing.expect(!first.readonly(work, false));
    try std.testing.expect(first.readonly(work, true));
    try std.testing.expect(first.readonly(game, false));
    try std.testing.expect(first.readonly(other, false));
    const expected = try std.fs.path.join(allocator, &.{
        root, "storage/work.d64",
    });
    defer allocator.free(expected);
    try std.testing.expectEqualStrings(expected, first.path(work));
    try std.testing.expectError(
        error.DiskCollectionInUse,
        Catalog.init(allocator, root),
    );

    const saved = try std.fs.cwd().openFile(first.path(work), .{
        .mode = .read_write,
    });
    try saved.writeAll("SAVED");
    saved.close();
    first.deinit();
    closed = true;

    var second = try Catalog.init(allocator, root);
    defer second.deinit();
    const persisted = try temporary.dir.readFileAlloc(
        allocator,
        "disks/storage/work.d64",
        1024 * 1024,
    );
    defer allocator.free(persisted);
    try std.testing.expectEqualStrings("SAVED", persisted[0..5]);
    const reopened = try second.find(&digest("storage/work.d64"));
    try std.testing.expectEqualStrings(expected, second.path(reopened));
}

test "catalog rejects hard-link aliases and unsafe lock paths" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.makePath("disks/storage");
    const root = try temporary.dir.realpathAlloc(allocator, "disks");
    defer allocator.free(root);
    const bytes = try allocator.alloc(u8, 174848);
    defer allocator.free(bytes);
    @memset(bytes, 0);
    try temporary.dir.writeFile(.{
        .sub_path = "disks/game.d64",
        .data = bytes,
    });
    const game = try std.fs.path.join(allocator, &.{ root, "game.d64" });
    defer allocator.free(game);
    const alias = try std.fs.path.join(allocator, &.{
        root, "storage/alias.d64",
    });
    defer allocator.free(alias);
    try std.posix.link(game, alias);

    try std.testing.expectError(
        error.UnsafeDiskImage,
        Catalog.init(allocator, root),
    );

    try temporary.dir.deleteFile("disks/storage/alias.d64");
    try temporary.dir.deleteFile("disks/.lock");
    try temporary.dir.writeFile(.{ .sub_path = "keep", .data = "precious" });
    try temporary.dir.symLink("../keep", "disks/.lock", .{});
    if (Catalog.init(allocator, root)) |catalog| {
        var unexpected = catalog;
        unexpected.deinit();
        return error.ExpectedUnsafeLockRejection;
    } else |_| {}
    var content: [8]u8 = undefined;
    const kept = try temporary.dir.readFile("keep", &content);
    try std.testing.expectEqualStrings("precious", kept);
}

fn digest(bytes: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

fn validSize(length: u64) bool {
    return switch (length) {
        174848, 175531, 196608, 197376, 205312, 206114 => true,
        else => false,
    };
}
