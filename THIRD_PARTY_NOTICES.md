# Third-party notices and distribution guidance

## Scope of the project license

The root MIT license covers project-owned host code, scripts, examples, and
documentation except files explicitly marked otherwise. The native SD2IEC
port's C code, headers, and VICE patch are GPL-2.0-only.
MIT does not relicense dependencies, downloaded toolchains, emulator cores,
machine ROMs, disk images, games, or sound recordings.

The permissive libretro API header and SDL licenses are compatible with
licensing our own code under MIT. MIT is also GPL-compatible: our code can
retain its MIT grant while a distributed combination must satisfy additional
GPL requirements. Do not describe a VICE-based distribution as MIT-only.

This records the pinned dependencies checked for this repository. It is not
a complete license audit of every component inside VICE or a redistribution
clearance for the compiled core and its embedded assets.

## VICE libretro core

Source: https://github.com/libretro/vice-libretro

Pinned revision: 9dba3735d988a857a596cabcc0281ad20bcc90e4

VICE's README and source notices specify GNU GPL version 2 or, at the user's
option, a later version. The checkout includes the GPL v2 text in COPYING.
Components within the source tree retain their own notices.

The host loads the core into its own process. Dynamic loading and the use of
a generic ABI are not automatic exemptions from copyleft. Before distributing
a host/core combination, determine the applicable combined-work obligations,
retain notices, and meet the GPL's corresponding-source requirements for the
distribution. A local build script is not itself a substitute for meeting
source obligations when distributing binaries.

The build scripts download VICE separately; its source and binaries are not
committed to this repository. They are not covered by the host's MIT grant.

The local `patches/vice-host-modem.patch` enables RS-232 resources, routes the
serial backend to project-owned `src/vice_modem.c`, exports a narrow host
configuration ABI, and guards ACIA snapshot stubs when serial is enabled.
VICE networking remains disabled. Patch context retains upstream's GPL
terms; project-owned adapter code is MIT-licensed. Distributed patched cores
must satisfy VICE's GPL obligations, including the patch and adapter sources.
The local core build records their hashes beside the upstream revision.

The local `patches/vice-host-sid.patch` routes SID register accesses
through the project-owned MIT adapter `src/vice_sid.c`. It supplies the
MIRROR/DUAL switch without copying VICE implementation code into the host.
Patch context retains upstream GPL terms, and distributed patched cores
must include the corresponding patch and adapter sources under applicable
GPL obligations. The build records their hashes in
`assets/cores/host-sid-sources.sha256`.

### Machine assets

VICE's README identifies Commodore machine ROMs as separately copyrighted.
The tested core embeds machine data. The GPL status of emulator code does
not by itself settle permission to redistribute ROM data. Review the
applicable asset rights before publishing core binaries or disk collections.

### Optional JiffyDOS assets

JiffyDOS is separately copyrighted commercial firmware, not public-domain
software or part of the project's MIT grant. Obtain C64 and matching drive
ROM images from an authorized seller and comply with its per-device or
emulation-environment licensing terms. No JiffyDOS ROMs are bundled here.

The official site provides manuals for free local reference but requests
no rehosting, except for function-key overlays. Downloaded PDFs and extracted
text remain ignored assets under `assets/bookshelf/jiffydos/`, not project code
or packaged documentation. See [asset provisioning](docs/jiffydos.md).

Official licensing and documentation: https://www.jiffydos.com/

### Optional Turbo Macro Pro documentation

STYLE publishes the native C64 editor/assembler documentation and shared
TMPx syntax at https://turbo.style64.org/docs/table-of-contents.
Locally curated text remains an ignored reference asset, not MIT-licensed
code or packaged project documentation. No publisher font
is bundled. See [the bookshelf reference](docs/turbo-macro-pro.md) for
sources, key-symbol conversion, and native-version caveats. Review
applicable rights before redistribution or broadcast.

## Native SD2IEC port

Source: https://sd2iec.de/

Evaluated source revision: 1.0.0atentdead0-57-ge2dd332

SD2IEC is GNU GPL version 2 **only**, not GPL-2.0-or-later. Retain its
copyright and contributor notices, including the FAT implementation's
separate notices. The port reuses source locally without committing
the upstream archive or binaries. Module/header hashes pin that source.

The native hardware layer and VICE adapter under `native/sd2iec/`, plus
`patches/vice-host-sd2iec.patch`, are explicitly GPL-2.0-only, not MIT.
Build/test scripts and documentation remain MIT. See the [port notes and
build recipe](native/sd2iec/README.md) and its copy of GPLv2 in `COPYING`.

The port combines the firmware with VICE in one process. Its separate
shared-library boundary is not a copyleft exemption. Before distributing
a combination, review the complete host/core distribution and meet the
GPLv2 corresponding-source, notice, and build-script obligations.

## tcpser modem emulator

Source: https://github.com/go4retro/tcpser

Pinned revision: fe7feff4862406b277e009d14c219f5d16cf1222

The upstream README specifies GNU GPL version 2 or, at the user's option,
a later version. Upstream identifies Jim Brain as the copyright holder;
retain upstream copyright and contributor notices. The pinned checkout
contains its license statement in README.md, not a separate COPYING file.

`scripts/build-tcpser.sh` downloads and builds the source without copying
implementation code into the MIT host. Source remains under ignored
`vendor/tcpser/`; the executable, upstream README, and revision record remain
under ignored `.tools/tcpser/`. The build does not start the program.
The opt-in host `--modem` option launches it as a separate child process,
communicating over private IP232 transport. No tcpser implementation code
is linked into the host. See [modem behavior](docs/modem.md).

If redistributing tcpser binaries, include the applicable GPL license text,
preserve notices, and meet the GPL's corresponding-source requirements for
the distribution, including any modifications and necessary build scripts.
A revision record or download script alone does not satisfy those duties.
Do not describe a bundle containing tcpser as MIT-only.

## Optional mechanical sound recordings

`scripts/fetch-mechanical-sounds.py` provisions separately licensed recordings
under ignored `assets/sounds/`, with attribution and provenance sidecars:

- "Commodore 64 keyboard sound" by ooguz (Ozcan Oguz), CC BY 4.0:
  https://freesound.org/people/ooguz/sounds/517432/
- "Button click microswitch" by michaelkoehler, CC BY 4.0:
  https://freesound.org/people/michaelkoehler/sounds/219015/
- "Light Switch (on / off)" by Breviceps, CC0 1.0:
  https://freesound.org/people/Breviceps/sounds/457037/

License links: https://creativecommons.org/licenses/by/4.0/ and
https://creativecommons.org/publicdomain/zero/1.0/.

The banks isolate, filter, trim, fade, and level-adjust public-preview
transients. Playback varies pitch/gain and mixes them with C64 audio. No
creator endorsement is implied. Preserve attribution, source/license links,
and the modification notice when redistributing banks. Include appropriate
CC BY credits in published captures or stream descriptions. These are not
MIT assets; no recordings are committed or bundled with project sources.
See [mechanical sounds](docs/mechanical-sounds.md) for recording limitations.

## libretro API header

Source: libretro-common/include/libretro.h in the pinned VICE checkout.

This header is MIT-licensed. Its notice explicitly applies to the API header,
not to the VICE implementation or all cores using that API.

> Copyright (C) 2010-2024 The RetroArch team
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in
> all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
> THE SOFTWARE.

## SDL2

Source: https://github.com/libsdl-org/SDL

Header revision: 5d249570393f7a37e037abf22cd6012a4cc56a71

The pinned SDL2 source uses the zlib license below. The host uses its headers
and dynamically loads the installed SDL2 runtime. Preserve upstream notices;
an installed or redistributed SDL build may have additional third-party
components that also need review.

> Copyright (C) 1997-2025 Sam Lantinga <slouken@libsdl.org>
>
> This software is provided 'as-is', without any express or implied
> warranty. In no event will the authors be held liable for any damages
> arising from the use of this software.
>
> Permission is granted to anyone to use this software for any purpose,
> including commercial applications, and to alter it and redistribute it
> freely, subject to the following restrictions:
>
> 1. The origin of this software must not be misrepresented; you must not
>    claim that you wrote the original software. If you use this software
>    in a product, an acknowledgment in the product documentation would be
>    appreciated but is not required.
> 2. Altered source versions must be plainly marked as such, and must not be
>    misrepresented as being the original software.
> 3. This notice may not be removed or altered from any source distribution.

## Optional Markdown renderer and system fonts

Source: https://www.cairographics.org/

The opt-in `--commentary` renderer dynamically loads the installed
`libcairo.so.2` runtime. Cairo's implementation is available under either
LGPL-2.1 or MPL-1.1, with some files under more permissive terms. No Cairo
implementation or font files are copied into this repository. The host
contains declarations of the stable C ABI, not Cairo implementation code.
If redistributing the runtime or its dependencies, preserve their notices
and satisfy the selected license's distribution obligations. Dynamic
loading does not remove those obligations.

The renderer also dynamically loads PangoCairo (`libpangocairo-1.0.so.0`)
for styled text layout and MD4C (`libmd4c.so.0`) for Markdown parsing.
Pango is LGPL-2.0-or-later; its GLib dependencies retain their own licenses.
MD4C is MIT-licensed. The adapters use their public C ABIs; no library
implementation is copied or bundled. When distributing these runtimes,
include their licenses and notices and meet applicable source obligations.

Sources: https://pango.gnome.org/ and https://github.com/mity/md4c

The renderer selects an installed monospace font through Pango. Font
licenses remain separate; no system font is bundled or relicensed under
the project's MIT license.

## Historical machine documentation

The optional bookshelf downloads Project 64 text transcriptions of the
Commodore 64 User's Guide and Programmer's Reference Guide from the Zimmers
archive. The original manuals and their transcriptions retain separate
copyright and notices; they are not covered by this project's MIT license.
The archive's public availability is not a redistribution grant.

Text downloads are operator-provisioned reference material under ignored
`assets/bookshelf/`, not vendored source or packaged application data. Preserve their
original notices and review use/redistribution rights before bundling manuals
or publishing excerpts, captures, or broadcasts containing their content.

Archive: https://www.zimmers.net/anonftp/pub/cbm/c64/manuals/index.html

## Optional BBS directory

The operator-provisioned `assets/bookshelf/bbs-directory.txt` is a dated
reference snapshot of https://www.c64bbslist.com/ and its embedded public
spreadsheet, credited there to Microtown BBS. The listing text remains
third-party reference material, not covered by the project MIT license.
Public access is not a redistribution grant. It is ignored, not packaged;
review applicable rights before redistribution or broadcast. See
[the directory reference](docs/bbs-directory.md) for provenance and limits.

## Optional Pi SDK resident dependencies

The TypeScript resident uses `@earendil-works/pi-coding-agent` 1.7.0 and its
Pi AI/agent-core packages (MIT), plus TypeBox (MIT). Development tooling
includes tsx (MIT), TypeScript (Apache-2.0), and Node.js type definitions
(MIT). The installed versions are recorded in `package-lock.json`; runtime
packages and transitive dependencies are installed under ignored
`node_modules/`, not vendored here.

Pi owns the provider and OAuth implementations. No upstream OAuth source
was copied into the application. Preserve dependency notices if bundling a
runtime or dependencies; inspect actual transitive package contents rather
than treating this short summary as a complete dependency license audit.
Standalone Python host-control scripts use the standard library only.

## Zig

The pinned Zig 0.15.2 distribution's root license is MIT (Expat). Its
toolchain also contains separately licensed components; retain their notices
if redistributing the toolchain. The root Zig notice is reproduced here:

> Copyright (c) Zig contributors
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in
> all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
> THE SOFTWARE.
