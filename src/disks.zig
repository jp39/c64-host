const std = @import("std");

pub const Info = struct {
    id: []const u8,
    label: ?[]const u8,
};
const Entry = struct { path: [:0]const u8, slot: ?usize = null };

// Fixed opaque identities make blank disks discoverable before creation.
// Filenames use the IDs directly; never hash file contents or box labels.
pub const storage_ids = [_][]const u8{
    "dc56061c52ac3f38d99d57938641d8b0e145166442e94cf9982081920a8b67ec",
    "62acc9a108e48d639d92b62f279b25e78be3426b1631ccd288a84e853fce8be9",
    "2a36bd153ec211511816f76951e8c81d0de073f8adad20260946d9bf47fb4d8e",
    "b31aae006dee5d6a3d3d013d4da307d84d35a4edca1f5b1962657213ebe417c6",
    "f7f5ae3c3591b55c16b28cfea9402b223dbffa1ea3766ad4c547cfc97b0bc86c",
    "b8dd7e76f0d6ce744d2ce7f3f0f75a0f1383a1fb049a4b65c01bcb0650555bcd",
};
pub const storage_names = blk: {
    var names: [storage_ids.len][]const u8 = undefined;
    for (storage_ids, 0..) |id, slot| {
        names[slot] = std.fmt.comptimePrint("{s}.d64", .{id});
    }
    break :blk names;
};
pub const max_label = 64;

pub fn validateLabel(label: []const u8) !void {
    if (label.len > max_label) return error.InvalidDiskLabel;
    for (label) |byte| {
        if (byte < 32 or byte > 126) return error.InvalidDiskLabel;
    }
}

/// Separate trusted roots, never model-provided paths. Software is always
/// protected. Storage slots materialize only on emulation-thread insertion.
pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    infos: std.ArrayList(Info) = .empty,
    entries: std.ArrayList(Entry) = .empty,
    software_lock: ?std.fs.File = null,
    storage_lock: ?std.fs.File = null,
    storage: ?std.fs.Dir = null,
    labels: ?*[storage_names.len][max_label]u8 = null,

    pub fn init(
        allocator: std.mem.Allocator,
        software_path: ?[]const u8,
        storage_path: ?[]const u8,
    ) !Catalog {
        var self: Catalog = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        errdefer self.deinit();
        const strings = self.arena.allocator();
        if (software_path) |software| {
            // A fresh build may have no provisioned software yet.
            if (std.fs.cwd().openDir(software, .{ .iterate = true })) |dir| {
                var directory = dir;
                defer directory.close();
                self.software_lock = try lockDirectory(directory);
                const root = try directory.realpathAlloc(strings, ".");
                var walker = try directory.walk(allocator);
                defer walker.deinit();
                while (try walker.next()) |entry| {
                    if (entry.kind != .file) continue;
                    const floppy = std.ascii.endsWithIgnoreCase(
                        entry.path,
                        ".d64",
                    );
                    const card = std.ascii.endsWithIgnoreCase(
                        entry.path,
                        ".img",
                    );
                    if (!floppy and !card) {
                        continue;
                    }
                    if (self.infos.items.len == 128 - storage_names.len) {
                        return error.TooManyDisks;
                    }
                    try validateImage(directory, entry.path);
                    try self.add(root, entry.path, null);
                }
            } else |err| {
                if (err != error.FileNotFound) return err;
            }
        }
        if (storage_path) |storage| {
            try std.fs.cwd().makePath(storage);
            // An iterable descriptor is syncable, unlike Linux O_PATH.
            self.storage = try std.fs.cwd().openDir(storage, .{
                .iterate = true,
            });
            self.storage_lock = try lockDirectory(self.storage.?);
            self.labels = try strings.create(
                [storage_names.len][max_label]u8,
            );
            const root = try self.storage.?.realpathAlloc(strings, ".");
            for (storage_names, 0..) |name, slot| {
                // Reject damaged/aliased existing images at startup, but
                // absence is expected and must not allocate a blank image.
                validateImage(self.storage.?, name) catch |err| {
                    if (err != error.FileNotFound) return err;
                };
                try self.add(root, name, slot);
                try self.loadLabel(self.infos.items.len - 1, slot);
            }
        }
        return self;
    }

    fn add(
        self: *Catalog,
        root: []const u8,
        name: []const u8,
        slot: ?usize,
    ) !void {
        if (name.len > 256 or !std.unicode.utf8ValidateSlice(name)) {
            return error.InvalidDiskLabel;
        }
        for (name) |byte| {
            if (byte < 32 or byte == 127) return error.InvalidDiskLabel;
        }
        const strings = self.arena.allocator();
        const prefix = if (slot != null) "storage" else "software";
        const label = try std.fmt.allocPrint(
            strings,
            "{s}/{s}",
            .{ prefix, name },
        );
        var id: []const u8 = undefined;
        if (slot) |i| {
            id = storage_ids[i];
        } else {
            id = try strings.dupe(u8, &digest(label));
        }
        try self.infos.append(strings, .{
            .id = id,
            .label = if (slot != null) null else label,
        });
        const full = try std.fs.path.join(strings, &.{ root, name });
        try self.entries.append(strings, .{
            .path = try strings.dupeZ(u8, full),
            .slot = slot,
        });
    }

    pub fn find(self: *const Catalog, id: []const u8) !usize {
        for (self.infos.items, 0..) |*info, i| {
            if (std.mem.eql(u8, info.id, id)) return i;
        }
        return error.UnknownDisk;
    }

    /// Update the box sticker, not the C64 header or disk identity.
    /// The controller receipt mutex protects label writes and snapshots.
    pub fn labelDisk(self: *Catalog, index: usize, label: []const u8) !void {
        try validateLabel(label);
        const slot = self.entries.items[index].slot orelse
            return error.SoftwareReadOnly;
        var name_buffer: [80]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "{s}.label", .{
            storage_names[slot],
        });
        var stage_buffer: [96]u8 = undefined;
        const stage = try std.fmt.bufPrint(&stage_buffer, ".{s}.writing", .{
            name,
        });
        const directory = self.storage.?;
        const file = try directory.createFile(stage, .{
            .exclusive = true,
            .mode = 0o600,
        });
        defer file.close();
        defer directory.deleteFile(stage) catch {};
        try file.writeAll(label);
        try file.sync();
        try directory.rename(stage, name);
        // A failed directory sync does not undo the rename. Reflect it in
        // memory and report uncertainty rather than encouraging a retry.
        self.setLabel(index, slot, label);
        std.posix.fsync(directory.fd) catch
            return error.LabelPersistenceUncertain;
    }

    fn setLabel(
        self: *Catalog,
        index: usize,
        slot: usize,
        label: []const u8,
    ) void {
        @memcpy(self.labels.?[slot][0..label.len], label);
        const value = self.labels.?[slot][0..label.len];
        self.infos.items[index].label = if (label.len == 0) null else value;
    }

    fn loadLabel(self: *Catalog, index: usize, slot: usize) !void {
        var buffer: [80]u8 = undefined;
        const name = try std.fmt.bufPrint(&buffer, "{s}.label", .{
            storage_names[slot],
        });
        const fd = std.posix.openat(self.storage.?.fd, name, .{
            .ACCMODE = .RDONLY,
            .NOFOLLOW = true,
            .NONBLOCK = true,
        }, 0) catch |err| {
            if (err == error.FileNotFound) return;
            return err;
        };
        const file: std.fs.File = .{ .handle = fd };
        defer file.close();
        const info = try file.stat();
        if (info.kind != .file or info.size > max_label or
            (try std.posix.fstat(fd)).nlink != 1)
        {
            return error.InvalidDiskLabel;
        }
        var content: [max_label]u8 = undefined;
        var reader = file.reader(&.{});
        const label = content[0..@intCast(info.size)];
        try reader.interface.readSliceAll(label);
        try validateLabel(label);
        self.setLabel(index, slot, label);
    }

    /// Called only by the emulation thread, immediately before mounting.
    /// Existing images are validated, never reformatted or overwritten.
    pub fn prepare(self: *const Catalog, index: usize) ![:0]const u8 {
        const entry = self.entries.items[index];
        if (entry.slot) |slot| {
            const directory = self.storage.?;
            const name = storage_names[slot];
            validateImage(directory, name) catch |err| {
                if (err != error.FileNotFound) return err;
                try createBlank(directory, slot);
            };
        }
        return entry.path;
    }

    pub fn device(
        self: *const Catalog,
        index: usize,
    ) @import("sdcard.zig").Device {
        return if (std.ascii.endsWithIgnoreCase(
            self.entries.items[index].path,
            ".img",
        )) .sd2iec else .@"1541";
    }

    pub fn hasCards(self: *const Catalog) bool {
        for (0..self.entries.items.len) |index| {
            if (self.device(index) == .sd2iec) return true;
        }
        return false;
    }

    pub fn isStorage(self: *const Catalog, index: usize) bool {
        return self.entries.items[index].slot != null;
    }

    pub fn readonly(self: *const Catalog, index: usize, requested: bool) bool {
        return !self.isStorage(index) or requested;
    }

    pub fn deinit(self: *Catalog) void {
        if (self.software_lock) |lock| lock.close();
        if (self.storage_lock) |lock| lock.close();
        if (self.storage) |*directory| directory.close();
        self.arena.deinit();
    }
};

fn lockDirectory(directory: std.fs.Dir) !std.fs.File {
    const fd = try std.posix.openat(directory.fd, ".lock", .{
        .ACCMODE = .RDWR,
        .CREAT = true,
        .NOFOLLOW = true,
        .NONBLOCK = true,
    }, 0o600);
    const lock: std.fs.File = .{ .handle = fd };
    errdefer lock.close();
    if ((try lock.stat()).kind != .file) return error.UnsafeDiskLock;
    if (!try lock.tryLock(.exclusive)) return error.DiskCollectionInUse;
    return lock;
}

fn validateImage(directory: std.fs.Dir, name: []const u8) !void {
    const fd = try std.posix.openat(directory.fd, name, .{
        .ACCMODE = .RDONLY,
        .NOFOLLOW = true,
        .NONBLOCK = true,
    }, 0);
    const file: std.fs.File = .{ .handle = fd };
    defer file.close();
    const info = try file.stat();
    if (info.kind != .file or (try std.posix.fstat(fd)).nlink != 1) {
        return error.UnsafeDiskImage;
    }
    if (std.ascii.endsWithIgnoreCase(name, ".img")) {
        if (!@import("sdcard.zig").validSize(info.size))
            return error.InvalidSdcardImage;
    } else if (!validSize(info.size)) return error.InvalidDiskSize;
}

fn sectors(track: usize) usize {
    return if (track <= 17) 21 else if (track <= 24) 19 else if (track <= 30)
        18
    else
        17;
}

fn createBlank(directory: std.fs.Dir, slot: usize) !void {
    // Build an ordinary 35-track CBM DOS 2A disk from its documented layout:
    // track 18 sector 0 is BAM/header; sector 1 is the empty directory.
    // Track 18 has 17 free sectors, but DOS excludes it from BLOCKS FREE.
    var image: [174848]u8 = @splat(0);
    const bam_offset = 17 * 21 * 256;
    const bam = image[bam_offset..][0..256];
    bam[0..4].* = .{ 18, 1, 0x41, 0 };
    for (1..36) |track| {
        const count = sectors(track);
        const entry = bam[4 * track ..][0..4];
        entry[0] = @intCast(count);
        for (0..count) |sector| {
            entry[1 + sector / 8] |= @as(u8, 1) << @intCast(sector % 8);
        }
    }
    bam[4 * 18] -= 2;
    bam[4 * 18 + 1] &= 0xfc;
    @memset(bam[0x90..0xab], 0xa0);
    const identity = storage_ids[slot];
    _ = std.ascii.upperString(bam[0x90..0xa0], identity[0..16]);
    _ = std.ascii.upperString(bam[0xa2..0xa4], identity[16..18]);
    bam[0xa5] = '2';
    bam[0xa6] = 'A';
    image[bam_offset + 256 + 1] = 0xff;

    // Publish only a complete image, without replacing an existing path.
    // A crash before publication leaves a staging file: report it rather
    // than silently cleaning up/retrying a possibly uncertain operation.
    var buffer: [96]u8 = undefined;
    const staging = try std.fmt.bufPrint(&buffer, ".{s}.creating", .{
        storage_names[slot],
    });
    const file = try directory.createFile(staging, .{
        .exclusive = true,
        .mode = 0o600,
    });
    defer file.close();
    var published = false;
    defer if (!published) directory.deleteFile(staging) catch {};
    try file.writeAll(&image);
    try file.sync();
    try std.posix.linkat(
        directory.fd,
        staging,
        directory.fd,
        storage_names[slot],
        0,
    );
    published = true;
    try directory.deleteFile(staging);
    try std.posix.fsync(directory.fd);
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

test "SD cards share opaque catalog IDs and forced software protection" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const card = try temporary.dir.createFile("music.IMG", .{});
    try card.writeAll(&@as([512]u8, @splat(0)));
    card.close();
    const root = try temporary.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);

    {
        var catalog = try Catalog.init(allocator, root, null);
        defer catalog.deinit();
        try std.testing.expectEqual(@as(usize, 1), catalog.infos.items.len);
        try std.testing.expect(catalog.hasCards());
        try std.testing.expectEqual(.sd2iec, catalog.device(0));
        try std.testing.expectEqual(@as(usize, 0), try catalog.find(
            catalog.infos.items[0].id,
        ));
        try std.testing.expect(catalog.readonly(0, false));
        try std.testing.expectError(
            error.SoftwareReadOnly,
            catalog.labelDisk(0, "NO"),
        );
        try std.testing.expect(std.ascii.endsWithIgnoreCase(
            try catalog.prepare(0),
            "music.img",
        ));
    }

    // Reject malformed envelopes before boot, not during a live transfer.
    const short = try temporary.dir.createFile("short.img", .{});
    try short.writeAll("bad");
    short.close();
    try std.testing.expectError(
        error.InvalidSdcardImage,
        Catalog.init(allocator, root, null),
    );
}

test "lazy disks, direct persistence, forced software protection, and locks" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.makePath("software/storage");
    const root = try temporary.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const software = try std.fs.path.join(allocator, &.{ root, "software" });
    defer allocator.free(software);
    const storage = try std.fs.path.join(allocator, &.{ root, "storage" });
    defer allocator.free(storage);
    const bytes = try allocator.alloc(u8, 174848);
    defer allocator.free(bytes);
    @memset(bytes, 0);
    try temporary.dir.writeFile(.{
        .sub_path = "software/storage/game.d64",
        .data = bytes,
    });
    try temporary.dir.symLink("storage", "software/linked", .{});

    var catalog = try Catalog.init(allocator, software, storage);
    var closed = false;
    defer if (!closed) catalog.deinit();
    try std.testing.expectEqual(@as(usize, 7), catalog.infos.items.len);
    const game = try catalog.find(&digest("software/storage/game.d64"));
    const work = try catalog.find(storage_ids[0]);
    const first_relative = try std.fs.path.join(allocator, &.{
        "storage", storage_names[0],
    });
    defer allocator.free(first_relative);
    const second_relative = try std.fs.path.join(allocator, &.{
        "storage", storage_names[1],
    });
    defer allocator.free(second_relative);
    try std.testing.expect(catalog.readonly(game, false));
    try std.testing.expect(!catalog.readonly(work, false));
    try std.testing.expect(catalog.readonly(work, true));
    try std.testing.expectError(error.FileNotFound, temporary.dir.access(
        first_relative,
        .{},
    ));
    try std.testing.expectError(
        error.DiskCollectionInUse,
        Catalog.init(allocator, null, storage),
    );
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        catalog.infos.items[work].label,
    );
    try catalog.labelDisk(work, "My projects");
    try std.testing.expectEqualStrings(
        "My projects",
        catalog.infos.items[work].label.?,
    );
    try std.testing.expectError(error.FileNotFound, temporary.dir.access(
        first_relative,
        .{},
    ));
    try std.testing.expectError(
        error.SoftwareReadOnly,
        catalog.labelDisk(game, "Not writable"),
    );
    try std.testing.expectError(
        error.InvalidDiskLabel,
        catalog.labelDisk(work, "bad\nlabel"),
    );
    const path = try catalog.prepare(work);
    const saved = try std.fs.cwd().openFile(path, .{ .mode = .read_write });
    try saved.writeAll("SAVED");
    saved.close();
    _ = try catalog.prepare(work);
    catalog.deinit();
    closed = true;

    var second = try Catalog.init(allocator, software, storage);
    defer second.deinit();
    const reopened = try second.find(storage_ids[0]);
    try std.testing.expectEqualStrings(
        "My projects",
        second.infos.items[reopened].label.?,
    );
    try second.labelDisk(reopened, "");
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        second.infos.items[reopened].label,
    );
    const file = try std.fs.cwd().openFile(try second.prepare(reopened), .{});
    defer file.close();
    var content: [5]u8 = undefined;
    var reader = file.reader(&.{});
    try reader.interface.readSliceAll(&content);
    try std.testing.expectEqualStrings("SAVED", &content);
    try std.testing.expectError(error.FileNotFound, temporary.dir.access(
        second_relative,
        .{},
    ));
}

test "unsafe storage and lock paths fail without overwriting content" {
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const root = try temporary.dir.realpathAlloc(allocator, ".");
    defer allocator.free(root);
    try temporary.dir.writeFile(.{ .sub_path = "keep", .data = "precious" });
    try temporary.dir.symLink("keep", storage_names[0], .{});
    if (Catalog.init(allocator, null, root)) |result| {
        var unexpected = result;
        unexpected.deinit();
        return error.ExpectedUnsafeImageRejection;
    } else |_| {}
    try temporary.dir.deleteFile(storage_names[0]);
    try std.posix.linkat(
        temporary.dir.fd,
        "keep",
        temporary.dir.fd,
        storage_names[0],
        0,
    );
    try std.testing.expectError(
        error.UnsafeDiskImage,
        Catalog.init(allocator, null, root),
    );
    try temporary.dir.deleteFile(storage_names[0]);

    var catalog = try Catalog.init(allocator, null, root);
    const slot = try catalog.find(storage_ids[0]);
    const staging = try std.fmt.allocPrint(allocator, ".{s}.creating", .{
        storage_names[0],
    });
    defer allocator.free(staging);
    try temporary.dir.writeFile(.{
        .sub_path = staging,
        .data = "unfinished",
    });
    try std.testing.expectError(error.PathAlreadyExists, catalog.prepare(slot));
    try std.testing.expectError(error.FileNotFound, temporary.dir.access(
        storage_names[0],
        .{},
    ));
    catalog.deinit();

    try temporary.dir.deleteFile(".lock");
    try temporary.dir.symLink("keep", ".lock", .{});
    if (Catalog.init(allocator, null, root)) |result| {
        var unexpected = result;
        unexpected.deinit();
        return error.ExpectedUnsafeLockRejection;
    } else |_| {}
    var content: [8]u8 = undefined;
    try std.testing.expectEqualStrings("precious", try temporary.dir.readFile(
        "keep",
        &content,
    ));
}
