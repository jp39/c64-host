const std = @import("std");
const Frame = @import("frame.zig").Frame;
const symbols = @import("text_symbols.zig");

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

pub const Screen = struct {
    rows: [lines][columns]u21 = undefined,
    placeholder_count: usize = 0,
    // Internal recognition failures, excluding recognized ROM symbols.
    unmatched_cells: usize = 0,
    bank_letters: usize = 0,

    // Four UTF-8 bytes per scalar is sufficient even for legacy symbols
    // outside the BMP. Storage belongs to the caller until JSON is sent.
    pub const Storage = [lines][columns * 4]u8;

    pub fn utf8(self: *const Screen, storage: *Storage) ![lines][]const u8 {
        var rows: [lines][]const u8 = undefined;
        for (self.rows, storage, &rows) |row, *buffer, *encoded| {
            var size: usize = 0;
            for (row) |ch| {
                size += try std.unicode.utf8Encode(ch, buffer[size..]);
            }
            encoded.* = buffer[0..size];
        }
        return rows;
    }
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

    const Match = struct { ch: u21 = unknown, recognized: bool = false };

    fn match(
        self: *const Charset,
        bank: usize,
        mask: u64,
    ) Match {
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
            if (result.ch != unknown and result.ch != ascii) return .{};
            result.ch = ascii;
        }
        if (result.ch != unknown) return result;

        // Preserve reversed ASCII text as before. For graphics, prefer an
        // exact visual shape over its inverse (complementary blocks often
        // have separate Unicode names). Normalize inversion only if needed.
        for ([_]bool{ false, true }) |inverse| {
            var candidate: ?u21 = null;
            for (self.masks[bank], 0..) |normal, code| {
                const expected = if (inverse) ~normal else normal;
                if (mask != expected) continue;
                const ch = symbols.graphic(code, bank) orelse continue;
                if (candidate != null and candidate.? != ch) return .{};
                candidate = ch;
            }
            if (candidate) |ch| return .{ .ch = ch, .recognized = true };
        }
        return result;
    }

    pub fn recognize(self: *const Charset, frame: Frame) !Screen {
        if (frame.width != frame_width or frame.height != frame_height or
            frame.pixels.len == 0) return error.UnsupportedTextFrame;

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
                    // The banks' primary alphabet provides stronger
                    // evidence than uppercase aliases or graphic shapes.
                    if (!glyph.multicolor) {
                        for (self.masks[bank][1..27]) |letter| {
                            if (glyph.mask == letter or
                                glyph.mask == ~letter)
                            {
                                screen.bank_letters += 1;
                                break;
                            }
                        }
                    }
                    screen.rows[y][x] = matched.ch;
                    if (matched.ch == unknown) screen.placeholder_count += 1;
                    if (!matched.recognized) screen.unmatched_cells += 1;
                }
            }
        }

        // This is a conservative heuristic, not a VIC display-mode detector.
        const area = columns * lines * cell * cell;
        if (background_pixels <= area / 2) return error.UnrecognizedTextScreen;
        const screen = choose(screens[0], screens[1]);
        // Keep readable cells even when most of the grid is unknown.
        // A placeholder is not grounds to discard unrelated valid text.
        if (!hasText(&screen)) return error.UnrecognizedTextScreen;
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
    if (first.bank_letters > second.bank_letters) return first;
    if (second.bank_letters > first.bank_letters) return second;
    if (first.placeholder_count < second.placeholder_count) return first;
    if (second.placeholder_count < first.placeholder_count) return second;

    // Unicode graphics can explain the same pixels as the other bank's
    // letters. Prefer the interpretation with more ordinary text, rather
    // than replacing an editor's lowercase letters with graphic symbols.
    const first_text = textCount(&first);
    const second_text = textCount(&second);
    if (first_text > second_text) return first;
    if (second_text > first_text) return second;

    // When both banks explain equally many pixels, keep only agreements.
    var result: Screen = .{
        .unmatched_cells = @max(first.unmatched_cells, second.unmatched_cells),
    };
    for (&result.rows, first.rows, second.rows) |*row, a, b| {
        for (row, a, b) |*ch, left_ch, right_ch| {
            ch.* = if (left_ch == right_ch) left_ch else unknown;
            if (ch.* == unknown) result.placeholder_count += 1;
            // Keep ambiguous bank readings as placeholders, and distinguish
            // them from exact ROM graphics in internal diagnostics.
            if (left_ch != right_ch) result.unmatched_cells += 1;
        }
    }
    return result;
}

fn textCount(screen: *const Screen) usize {
    var count: usize = 0;
    for (&screen.rows) |row| {
        for (row) |ch| {
            if (ch > ' ' and ch < 0x7f and ch != unknown) count += 1;
        }
    }
    return count;
}

fn hasText(screen: *const Screen) bool {
    // Graphics alone must not make a bitmap look like readable text.
    return textCount(screen) > 0;
}

fn color(frame: Frame, x: usize, y: usize) u24 {
    return @bitCast(frame.rgb(x, y));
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

fn expectRow(expected: []const u8, actual: []const u21) !void {
    var chars = (try std.unicode.Utf8View.init(expected)).iterator();
    for (actual) |ch| {
        try std.testing.expectEqual(chars.nextCodepoint(), @as(?u21, ch));
    }
    try std.testing.expect(chars.nextCodepoint() == null);
}

test "Unicode symbols, exact block shapes, and UTF-8 cell boundaries" {
    var rom: [rom_size]u8 = @splat(0);
    const a: u64 = 0x1234_5678_9abc_def0;
    std.mem.writeInt(u64, rom[8..16], a, .big);
    std.mem.writeInt(u64, rom[2048 + 8 ..][0..8], a ^ 3, .big);
    const pound: u64 = 0x1020_3040_5060_7080;
    const fragment: u64 = 0x1122_3344_5566_7788;
    const heart: u64 = 0x0102_0304_0506_0708;
    const block: u64 = 0xffff_ffff_0000_0000;
    for ([_]usize{ 0, 2048 }) |base| {
        std.mem.writeInt(u64, rom[base + 28 * 8 ..][0..8], pound, .big);
        std.mem.writeInt(u64, rom[base + 68 * 8 ..][0..8], fragment, .big);
        std.mem.writeInt(u64, rom[base + 83 * 8 ..][0..8], heart, .big);
        std.mem.writeInt(u64, rom[base + 97 * 8 ..][0..8], block, .big);
        std.mem.writeInt(u64, rom[base + 98 * 8 ..][0..8], ~block, .big);
    }
    const charset = try Charset.fromRom(&rom);

    try std.testing.expectEqual(@as(u21, 'A'), charset.match(0, ~a).ch);
    try std.testing.expectEqual(
        @as(u21, 0x2665),
        charset.match(0, heart).ch,
    );
    try std.testing.expectEqual(
        @as(u21, 0x00a3),
        charset.match(0, pound).ch,
    );
    try std.testing.expectEqual(
        @as(u21, 0x1fb77),
        charset.match(0, fragment).ch,
    );
    try std.testing.expectEqual(
        @as(u21, 0x258c),
        charset.match(0, block).ch,
    );
    try std.testing.expectEqual(
        @as(u21, 0x2584),
        charset.match(0, ~block).ch,
    );
    try std.testing.expectEqual(@as(?u21, 0x1fb7f), symbols.graphic(122, 0));
    try std.testing.expectEqual(@as(?u21, 0x2713), symbols.graphic(122, 1));

    // Pixel-identical symbols with conflicting meanings stay unknown.
    var ambiguous = charset;
    ambiguous.masks[0][84] = heart;
    try std.testing.expectEqual(
        @as(u21, '~'),
        ambiguous.match(0, heart).ch,
    );
    // Duplicate names for the same central line do not create ambiguity.
    ambiguous = charset;
    ambiguous.masks[0][64] = heart;
    ambiguous.masks[0][67] = heart;
    ambiguous.masks[0][83] = 0;
    try std.testing.expectEqual(
        @as(u21, 0x2500),
        ambiguous.match(0, heart).ch,
    );

    var screen: Screen = .{};
    for (&screen.rows) |*row| @memset(row, ' ');
    screen.rows[0][0] = 'A';
    screen.rows[0][1] = 0x2665;
    screen.rows[0][2] = 0x1fb72;
    screen.rows[0][39] = 0x2190;
    var storage: Screen.Storage = undefined;
    const rows = try screen.utf8(&storage);
    try std.testing.expect(std.unicode.utf8ValidateSlice(rows[0]));
    try std.testing.expectEqual(
        @as(usize, columns),
        try std.unicode.utf8CountCodepoints(rows[0]),
    );
    try std.testing.expectEqualStrings("A\u{2665}\u{1fb72}", rows[0][0..8]);
    try std.testing.expect(std.mem.endsWith(u8, rows[0], "\u{2190}"));
    try std.testing.expect(hasText(&screen));
    screen.rows[0][0] = ' ';
    try std.testing.expect(!hasText(&screen));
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
    try expectRow("AA ~~", screen.rows[0][0..5]);
    try std.testing.expectEqual(@as(usize, 2), screen.placeholder_count);
    try expectRow(" " ** columns, &screen.rows[24]);

    // Preserve recognized graphics without marking them as failures.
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
    try expectRow("\u{250c}" ** 32, decorated.rows[1][0..32]);
    try std.testing.expectEqual(@as(usize, 2), decorated.placeholder_count);
    try std.testing.expectEqual(@as(usize, 2), decorated.unmatched_cells);

    // A row of genuinely unmatched cells must not discard the readable
    // first row. The former 20-cell ceiling rejected this partial screen.
    for (0..columns) |x| {
        for (0..64) |bit| {
            const shift: u6 = @intCast(63 - bit);
            if (((synthetic_a ^ 1) >> shift) & 1 == 0) continue;
            const offset = (top + 2 * cell + bit / cell) * frame.pitch +
                (left + x * cell + bit % cell) * 4;
            pixels[offset] = 1;
        }
    }
    const partial = try charset.recognize(frame);
    try expectRow("AA ~~", partial.rows[0][0..5]);
    try expectRow("~" ** columns, &partial.rows[2]);
    try std.testing.expectEqual(@as(usize, 42), partial.placeholder_count);
    try std.testing.expectEqual(@as(usize, 42), partial.unmatched_cells);

    // Arbitrary border pixels, including playback raster effects, must
    // not affect recognition of the unchanged text grid.
    for (0..frame_height) |y| {
        for (0..frame_width) |x| {
            if (y >= top and y < bottom and x >= left and x < right) {
                continue;
            }
            const shade: u8 = @intCast((x + y) % 251);
            pixels[y * frame.pitch + x * 4] = shade;
        }
    }
    const raster = try charset.recognize(frame);
    try std.testing.expectEqualDeep(partial, raster);

    // Graphics and unknown cells alone still do not establish readable text.
    for (0..cell) |dy| {
        const offset = (top + dy) * frame.pitch + left * 4;
        @memset(pixels[offset..][0 .. columns * cell * 4], 0);
    }
    try std.testing.expectError(
        error.UnrecognizedTextScreen,
        charset.recognize(frame),
    );

    @memset(pixels, 0);
    try std.testing.expectError(
        error.UnrecognizedTextScreen,
        charset.recognize(frame),
    );

    // A one-pixel shift is not evidence of stock-font text, even though
    // the frame dimensions are supported and the background is dominant.
    for (0..64) |bit| {
        const shift: u6 = @intCast(63 - bit);
        if ((synthetic_a >> shift) & 1 == 0) continue;
        const offset = (top + bit / cell) * frame.pitch +
            (left + 1 + bit % cell) * 4;
        pixels[offset] = 1;
    }
    try std.testing.expectError(
        error.UnrecognizedTextScreen,
        charset.recognize(frame),
    );

    var unsupported = frame;
    unsupported.width -= 1;
    try std.testing.expectError(
        error.UnsupportedTextFrame,
        charset.recognize(unsupported),
    );
    try std.testing.expectError(
        error.InvalidTextCharset,
        Charset.fromRom(rom[0..8]),
    );
}
