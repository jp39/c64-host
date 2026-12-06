// Unicode names for stock C64 screen glyphs, not PETSCII control bytes.
// This project-owned mapping uses standardized character identities; no
// font, conversion library, or third-party mapping implementation is used.
// References and compatibility rules are in docs/text-symbols.md.

pub fn graphic(code: usize, bank: usize) ?u21 {
    switch (code) {
        28 => return 0x00a3, // Pound sign.
        30 => return 0x2191, // Dedicated up arrow, not cursor movement.
        31 => return 0x2190, // Dedicated left arrow.
        else => {},
    }
    if (code < 64 or code >= 128) return null;
    if (bank == 1) switch (code) {
        65...90 => return null, // Uppercase letters, handled as ASCII.
        94 => return 0x1fb96, // Inverse checkerboard fill.
        95 => return 0x1fb98, // Diagonal fill.
        105 => return 0x1fb99, // Opposite diagonal fill.
        122 => return 0x2713, // Check mark instead of corner fragment.
        else => {},
    };
    return graphics[code - 64];
}

// Screen codes 64..127 in the uppercase/graphics bank. Shared shapes in
// the lowercase/uppercase bank use these entries except as noted above.
// Space aliases normalize to ordinary space, consistent with text output.
// Duplicate central lines (64/67 and 66/93) use the same box-line symbol;
// pixels cannot distinguish alternate Unicode names for identical shapes.
const graphics = [64]u21{
    0x2500,  0x2660,  0x2502,  0x2500, 0x1fb77, 0x1fb76, 0x1fb7a, 0x1fb71,
    0x1fb74, 0x256e,  0x2570,  0x256f, 0x1fb7c, 0x2572,  0x2571,  0x1fb7d,
    0x1fb7e, 0x25cf,  0x1fb7b, 0x2665, 0x1fb70, 0x256d,  0x2573,  0x25cb,
    0x2663,  0x1fb75, 0x2666,  0x253c, 0x1fb8c, 0x2502,  0x03c0,  0x25e5,
    0x0020,  0x258c,  0x2584,  0x2594, 0x2581,  0x258f,  0x2592,  0x2595,
    0x1fb8f, 0x25e4,  0x1fb87, 0x251c, 0x2597,  0x2514,  0x2510,  0x2582,
    0x250c,  0x2534,  0x252c,  0x2524, 0x258e,  0x258d,  0x1fb88, 0x1fb82,
    0x1fb83, 0x2583,  0x1fb7f, 0x2596, 0x259d,  0x2518,  0x2598,  0x259a,
};
