const std = @import("std");
const Frame = @import("frame.zig").Frame;

pub const columns = 40;
pub const lines = 25;
pub const rom_size = 4096;

// Native pixels of the default bordered PAL output from the pinned core.
const frame_width = 384;
const frame_height = 272;
const cell = 8;
const left = 32;
const top = 35;
const right = left + columns * cell;
const bottom = top + lines * cell;
const unknown = '~';
const max_unmatched = 20;

pub const Screen = struct {
    rows: [lines][columns]u8 = undefined,
    unknown_cells: usize = 0,
    // Recognition failures, excluding exact ROM graphics shown as '~'.
    unmatched_cells: usize = 0,
};

pub const Charset = struct {
    masks: [2][128]u64,

    pub fn fromRom(rom: []const u8) !Charset {
        if (rom.len != rom_size) return error.InvalidTextCharset;
        // The two stock banks are uppercase/graphics and lowercase/uppercase.
        // Each occupies 2 KiB, including its reversed characters.
        var charset: Charset = undefined;
        for (&charset.masks, 0..) |*masks, bank| {
            const start = bank * (rom_size / 2);
            for (masks, 0..) |*mask, code| {
                const bytes = rom[start + code * cell ..][0..cell];
                mask.* = std.mem.readInt(u64, bytes, .big);
            }
            if (masks[32] != 0 or masks[1] == 0) {
                return error.InvalidTextCharset;
            }
        }
        return charset;
    }

    const Match = struct { ch: u8 = unknown, recognized: bool = false };

    fn match(self: *const Charset, bank: usize, mask: u64) Match {
        // A reversed space can be the blinking cursor. Neither contains
        // a printable mark, and its location is not inferred here.
        if (mask == 0 or mask == std.math.maxInt(u64)) {
            return .{ .ch = ' ', .recognized = true };
        }
        var result: Match = .{};
        for (self.masks[bank], 0..) |normal, code| {
            if (mask != normal and mask != ~normal) continue;
            result.recognized = true;
            const ascii = printable(code, bank) orelse continue;
            if (result.ch != unknown) return .{};
            result.ch = ascii;
        }
        return result;
    }

    pub fn recognize(self: *const Charset, frame: Frame) !Screen {
        if (frame.width != frame_width or frame.height != frame_height or
            frame.pixels.len == 0) return error.UnsupportedTextFrame;
        if (!hasBorder(frame)) return error.UnsupportedTextFrame;

        const background = backgroundCandidate(frame);
        var background_pixels: usize = 0;
        var screens = [2]Screen{ .{}, .{} };
        for (0..lines) |y| {
            for (0..columns) |x| {
                const glyph = readCell(frame, x, y, background);
                background_pixels += cell * cell - @popCount(glyph.mask);
                for (&screens, 0..) |*screen, bank| {
                    const matched: Match = if (glyph.multicolor)
                        .{}
                    else
                        self.match(bank, glyph.mask);
                    screen.rows[y][x] = matched.ch;
                    if (matched.ch == unknown) screen.unknown_cells += 1;
                    if (!matched.recognized) screen.unmatched_cells += 1;
                }
            }
        }

        // This is a conservative heuristic, not a VIC display-mode detector.
        const area = columns * lines * cell * cell;
        if (background_pixels <= area / 2) return error.UnrecognizedTextScreen;
        const screen = choose(screens[0], screens[1]);
        if (screen.unmatched_cells > max_unmatched or !hasText(&screen)) {
            return error.UnrecognizedTextScreen;
        }
        return screen;
    }
};

fn printable(code: usize, bank: usize) ?u8 {
    return @intCast(switch (code) {
        0, 27 => code + 64,
        1...26 => code + @as(usize, if (bank == 0) 64 else 96),
        29 => ']',
        33...63 => code,
        65...90 => if (bank == 1) code else return null,
        else => return null,
    });
}

fn choose(first: Screen, second: Screen) Screen {
    if (first.unknown_cells < second.unknown_cells) return first;
    if (second.unknown_cells < first.unknown_cells) return second;

    // When both banks explain equally many pixels, keep only agreements.
    var result: Screen = .{
        .unmatched_cells = @max(first.unmatched_cells, second.unmatched_cells),
    };
    for (&result.rows, first.rows, second.rows) |*row, a, b| {
        for (row, a, b) |*ch, left_ch, right_ch| {
            ch.* = if (left_ch == right_ch) left_ch else unknown;
            if (ch.* == unknown) result.unknown_cells += 1;
            // Bank ambiguity is not a recognized graphic. Keep rejecting
            // screens dominated by conflicting uppercase/lowercase readings.
            if (left_ch != right_ch) result.unmatched_cells += 1;
        }
    }
    return result;
}

fn hasText(screen: *const Screen) bool {
    for (&screen.rows) |row| {
        for (row) |ch| if (ch != ' ' and ch != unknown) return true;
    }
    return false;
}

fn color(frame: Frame, x: usize, y: usize) u24 {
    return @bitCast(frame.rgb(x, y));
}

fn hasBorder(frame: Frame) bool {
    const border = color(frame, 0, 0);
    for (left..right) |x| {
        if (color(frame, x, top - 1) != border or
            color(frame, x, bottom) != border) return false;
    }
    for (top..bottom) |y| {
        if (color(frame, left - 1, y) != border or
            color(frame, right, y) != border) return false;
    }
    return true;
}

fn backgroundCandidate(frame: Frame) u24 {
    // Find a majority color without assuming a palette or sorting pixels.
    // The recognition pass verifies that this candidate has a majority.
    var candidate: u24 = 0;
    var votes: usize = 0;
    for (top..bottom) |y| {
        for (left..right) |x| {
            const pixel = color(frame, x, y);
            if (votes == 0) candidate = pixel;
            if (candidate == pixel) votes += 1 else votes -= 1;
        }
    }
    return candidate;
}

const Glyph = struct { mask: u64 = 0, multicolor: bool = false };

fn readCell(frame: Frame, column: usize, row: usize, background: u24) Glyph {
    var glyph: Glyph = .{};
    var ink: ?u24 = null;
    for (0..cell) |dy| {
        for (0..cell) |dx| {
            const pixel = color(
                frame,
                left + column * cell + dx,
                top + row * cell + dy,
            );
            glyph.mask <<= 1;
            if (pixel == background) continue;
            glyph.mask |= 1;
            if (ink) |previous| {
                if (previous != pixel) glyph.multicolor = true;
            } else ink = pixel;
        }
    }
    return glyph;
}

test "exact, reverse, cursor, and unknown glyphs from synthetic pixels" {
    var rom: [rom_size]u8 = @splat(0);
    const synthetic_a: u64 = 0x1234_5678_9abc_def0;
    std.mem.writeInt(u64, rom[8..16], synthetic_a, .big);
    const lower_a = rom_size / 2 + cell;
    std.mem.writeInt(u64, rom[lower_a..][0..cell], synthetic_a ^ 3, .big);
    const synthetic_graphic: u64 = 0xff00_0000_0000_0000;
    std.mem.writeInt(u64, rom[112 * cell ..][0..cell], synthetic_graphic, .big);
    const charset = try Charset.fromRom(&rom);
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(u8, frame_width * frame_height * 4);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    const frame: Frame = .{
        .pixels = pixels,
        .width = frame_width,
        .height = frame_height,
        .pitch = frame_width * 4,
        .format = 1,
    };

    const masks = [_]u64{
        synthetic_a,
        ~synthetic_a,
        std.math.maxInt(u64),
        synthetic_a ^ 1,
        synthetic_a,
    };
    for (masks, 0..) |mask, x| {
        for (0..64) |bit| {
            const shift: u6 = @intCast(63 - bit);
            if ((mask >> shift) & 1 == 0) continue;
            const offset = (top + bit / cell) * frame.pitch +
                (left + x * cell + bit % cell) * 4;
            pixels[offset] = if (x == 4 and bit == 3) 2 else 1;
        }
    }

    const screen = try charset.recognize(frame);
    try std.testing.expectEqualStrings("AA ~~", screen.rows[0][0..5]);
    try std.testing.expectEqual(@as(usize, 2), screen.unknown_cells);
    try std.testing.expectEqualStrings(" " ** columns, &screen.rows[24]);

    // A directory can contain more than 20 decorative PETSCII cells.
    // Preserve placeholders, but exact ROM graphics are not failed matches.
    for (0..32) |x| {
        for (0..64) |bit| {
            const shift: u6 = @intCast(63 - bit);
            if ((synthetic_graphic >> shift) & 1 == 0) continue;
            const offset = (top + cell + bit / cell) * frame.pitch +
                (left + x * cell + bit % cell) * 4;
            pixels[offset] = 1;
        }
    }
    const decorated = try charset.recognize(frame);
    try std.testing.expectEqualStrings("~" ** 32, decorated.rows[1][0..32]);
    try std.testing.expectEqual(@as(usize, 34), decorated.unknown_cells);
    try std.testing.expectEqual(@as(usize, 2), decorated.unmatched_cells);

    @memset(pixels, 0);
    try std.testing.expectError(
        error.UnrecognizedTextScreen,
        charset.recognize(frame),
    );
    pixels[(top - 1) * frame.pitch + left * 4] = 3;
    try std.testing.expectError(
        error.UnsupportedTextFrame,
        charset.recognize(frame),
    );
    try std.testing.expectError(
        error.InvalidTextCharset,
        Charset.fromRom(rom[0..8]),
    );
}
