# Optional JiffyDOS firmware and manual

JiffyDOS accelerates compatible disk transfers without speeding up the C64
CPU or keyboard entry. Games with their own loader may bypass it or require
stock firmware. The supported profile uses a C64 and a 1541-II drive.

## Obtain licensed ROM images

The [official JiffyDOS site](https://www.jiffydos.com/) lists authorized
sellers and explains licensing. RETRO Innovations offers digital images:

- [C64 KERNAL ROM overlay image][c64-image].
- [1541/1541C/1541-II DOS ROM overlay images][drive-images].

Choose digital **image** products, not physical ROM chips. Obtain both the
C64 and drive images. The seller specifies a separate license for each
computing device or emulation environment; confirm current purchase terms.
Keep purchase records and original downloads privately, outside Git.

## Install from jiffydos-collection.zip

Run from the repository root with your licensed archive. Install directly
into the pinned core's system-data directory; no second ROM directory or
source-copy staging tree is needed:

```bash
roms="${XDG_DATA_HOME:-$HOME/.local/share}/c64-resident/system/vice"
mkdir -p "$roms"
unzip -n -j /path/to/jiffydos-collection.zip \
  JiffyDOS_C64.bin JiffyDOS_1541-II.bin \
  JiffyDOS_1571_repl310654.bin JiffyDOS_1581.bin \
  -d "$roms"
```

This selects only four named files and flattens their paths. `-n` prevents
overwriting existing files. The collection used here has these names at
its top level; inspect other vendor archives with `unzip -l` and preserve
the exact destination names. Do not copy every ROM or disk into the live
system directory, trim images, or concatenate them speculatively.

| Installed file | Size | Purpose |
| --- | ---: | --- |
| `JiffyDOS_C64.bin` | 8192 bytes | Required C64 KERNAL |
| `JiffyDOS_1541-II.bin` | 16384 bytes | Required 1541-II drive ROM |
| `JiffyDOS_1571_repl310654.bin` | 32768 bytes | Additional core ROM lookup |
| `JiffyDOS_1581.bin` | 32768 bytes | Additional core ROM lookup |

The native host validates the required pair as regular, nonsymlink files
of the expected sizes before boot. Missing or invalid files cause an error,
not a fallback to stock. The other two files satisfy additional ROM lookups
made by the pinned core; they do not enable other model-selectable drives.
All ROMs remain ignored assets, not packaged project content.

## Select firmware

The resident launcher prepares the computer before Pi opens. If no host is
running, it prefers JiffyDOS when the licensed required pair is available;
otherwise it selects stock before starting. To require a startup profile:

```bash
./scripts/c64-pi --firmware jiffydos
# Or, for software that needs the original firmware:
./scripts/c64-pi --firmware stock
```

This preference applies only when off. Any responsive running host is
attached unchanged, even if its firmware differs or is unknown. Explicit
JiffyDOS without the required pair is an error. A failed JiffyDOS launch is
never retried with stock. `--attach` requires an existing host and never
starts one.

The model's separate power tool must explicitly choose
`power_on({"firmware":"jiffydos"})` or `power_on({"firmware":"stock"})` on
every call. Missing firmware is a schema error, even when already running;
there is no tool default. Check `power_status` for active firmware and
available profiles before choosing.

For operator-only manual startup, the native host accepts a firmware flag:

```bash
host_state="${XDG_STATE_HOME:-$HOME/.local/state}/c64-resident"
mkdir -p "$host_state"
./zig-out/bin/c64-host --firmware jiffydos --socket "$host_state/host.sock"
```

The native host's stock default for standalone use is not used by model
power-on: the adapter always passes the model's explicit choice.

For model `power_on` calls, a matching running machine is reused. A
different or unknown active firmware returns an error without changing the
machine. Save work and explicitly power off before changing profiles; no
implicit restart or fallback occurs. Older hosts report unknown firmware
and need an operator-approved rebuild and restart for profile selection,
but the launcher can attach to them as-is. Reset keeps the selected firmware.

The core uses true-drive emulation and disables automatic loading warp.
Wait for the JiffyDOS banner and BASIC READY prompt before entering commands.
Power-on success means video is available, not that boot has finished.

## Install the manual on the shelf

Visit the [official documentation page](https://www.jiffydos.com/). Under
Documentation, download these links into `bookshelf/jiffydos/`, using
the local names shown:

| Official link | Local filename |
| --- | --- |
| JiffyDOS User Manual (searchable) | `user-manual.pdf` |
| JiffyDOS Function Key Overlays | `function-key-overlays.pdf` |
| JiffyDOS C64 Installation Guide | `c64-installation.pdf` |
| JiffyDOS 1541 Installation Guide | `1541-installation.pdf` |
| JiffyDOS 1541 II Installation Guide | `1541-ii-installation.pdf` |

Create the directory first if needed. Keep existing copies rather than
silently overwriting them. Installation guides describe physical hardware
work, not emulator setup. The searchable user manual is version 6.01.

With Poppler's `pdftotext` installed, convert the manual to the fixed shelf
filename. This shell fragment refuses to overwrite an existing text file:

```bash
mkdir -p bookshelf
(
  set -o noclobber
  pdftotext -layout bookshelf/jiffydos/user-manual.pdf - \
    > bookshelf/jiffydos.txt
)
```

The resident exposes this as manual ID **`jiffydos`**, with the same bounded
search/read rules as the Commodore guides. For `--manual-dir DIR`, install
`jiffydos.txt` directly in that directory. Restart/reload the resident after
adding the ID or replacing cached book text. No character-prompt changes
are needed. The current local shelf already has the extracted v6.01 text.

The PDFs have a local provenance/checksum record. The official site permits
free manual downloads but asks for links to its main page and no rehosting,
except for overlays. Keep PDFs and extracted text local; they are not
MIT-licensed or redistributable project documentation.

## Verify

After the full native build and ROM provisioning, run:

```bash
python3 scripts/test-jiffydos.py
```

This needs `c1541` on PATH and uses fresh disposable hosts/disks. It checks
stock/JiffyDOS boot, load acceleration, save/reset/reload, and unchanged
source disks. `npm run test:host` also exercises firmware selection when
the licensed ROM pair is available; ordinary unit tests need no ROMs.

[c64-image]: https://store.go4retro.com/jiffydos-64-kernal-rom-overlay-image/
[drive-images]: https://store.go4retro.com/jiffydos-1541-dos-rom-overlay-image/
