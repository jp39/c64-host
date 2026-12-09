# Recognized C64 symbols in text observations

Text observations can represent stock-ROM graphics with standard Unicode,
without memory access, an OCR engine, or a bundled font. Unidentified,
multicolor, or ambiguous cells remain `~`. Partial recognition has no
per-cell rejection ceiling.

## Protocol and compatibility

The native `screen_text` request always returns Unicode text and symbols:

```json
{"id":1,"op":"screen_text"}
```

There is no format flag or ASCII mode. The response's fixed
`screen_text.encoding` marker is `unicode`. Each of the
25 rows contains exactly **40 Unicode scalar values**, including spaces.
Rows are UTF-8 JSON strings, not arrays of numeric screen codes. Unicode
rows can exceed 40 bytes; supplementary symbols use four UTF-8 bytes or
two JavaScript UTF-16 code units. Use code-point iteration to index cells,
not JavaScript `string.length` or byte offsets. Font coverage and terminal
display width can vary; the screen grid defines cell positions.

The resident validates the Unicode marker and each row's characters.
Older hosts produce an actionable upgrade error; there is no silent retry,
ASCII fallback, host restart, or mutation. Save work before deliberately
restarting an old host with a new build. Native clients that assume ASCII
bytes must update their cell indexing. Python callers use
`controller.screen_text()`; Python strings count Unicode code points.

No placeholder or recognition-quality counters are included in the
response. The grid itself identifies affected cells; font-bank selection
uses an internal placeholder count.

## Mapping and recognition

`src/text_symbols.zig` maps stock character-ROM bank/screen-code identities
to standardized Unicode shapes, not PETSCII output bytes or control codes.
It covers arrows, the pound sign, pi, card suits, box drawing, quadrants,
shading, and fractional blocks. Specialized shapes use Symbols for Legacy
Computing, U+1FB00 through U+1FBFF. No private-use font characters, combining
marks, or terminal control sequences are emitted.

Examples (shown as code points to keep project source ASCII):

| Symbol | Unicode |
| --- | --- |
| British pound sign | U+00A3 |
| Dedicated up arrow | U+2191 |
| Dedicated left arrow | U+2190 |
| Black spade suit | U+2660 |
| Black heart suit | U+2665 |
| Horizontal box line | U+2500 |
| Vertical box line | U+2502 |
| Upper-left box corner | U+250C |
| Left half block | U+258C |
| Horizontal fractional line | U+1FB77 |

The two banks assign different shapes to several codes. Primary alphabet
matches provide bank evidence; if needed, the recognizer compares coverage
and ordinary text, retaining only agreements on an unresolved tie. This
is still a visual heuristic: a glyph cannot reveal the original screen
code or an application's intended meaning when pixel shapes coincide.

Reversed ASCII text is normalized as before. Graphics prefer exact shapes
over inverted matches so complementary blocks retain their shape. Identical
central line aliases (screen codes 64/67 and 66/93) use the same box-line
character, rather than claiming to distinguish identical pixels. Ambiguous
shapes stay `~`. Empty and filled cells still read as spaces, since the
latter can be a blinking cursor. This does not add cursor detection or
preserve reverse-video styling and colors. Unicode symbols are output-only;
the typing tool continues to accept its existing ASCII input repertoire.

Frames with unsupported geometry, no majority background, or no readable
ASCII text still fail. Pixels outside the text grid are ignored; border
color effects do not prevent recognition. Graphics alone do not establish
a text screen. Screenshots remain appropriate for uncertain symbols or
visual information that text omits.

## Sources and licensing review

Character identities were checked against the [PETSCII reference][style],
[conventional mappings][mapping], Unicode's [legacy-computing chart][chart],
and the pinned C64 ROM glyph shapes. The project-owned mapping contains
standardized character identities; it does not copy a third-party mapping
implementation or library. No fonts or reference documents are bundled.

The inspected KreativeKorp mapping repository did not provide a clear
license grant in its root or tables README, so its tables were not imported
or generated into project code. STYLE's font has separate terms and is not
a project dependency. Keep future table/library imports subject to license
review rather than assuming reference-site availability grants a license.

[mapping]: https://www.kreativekorp.com/charset/map/petscii/
[style]: https://style64.org/petscii/
[chart]: https://www.unicode.org/charts/PDF/U1FB00.pdf
