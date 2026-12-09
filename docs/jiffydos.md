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
roms="assets/system/vice"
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


## Build and use

After provisioning ROMs under this host checkout's assets/system/vice,
run `./scripts/zig build -Doptimize=ReleaseSafe` to install them beneath
`zig-out/share/c64-host/system/vice/`. Keep these licensed files private.

```bash
./zig-out/bin/c64-host --firmware jiffydos
```

`--system-dir DIR` selects another explicit root containing `vice/`.
The native standalone default is stock; no failed launch falls back to
another firmware. Reset retains the selected firmware.

Manual downloads and the model-facing bookshelf belong to the resident
repository. No historical manual is packaged in this host repository.

## Verify

Run the paired-firmware check with disposable state and disks:

```bash
C64_TEST_SYSTEM="$PWD/zig-out/share/c64-host/system" \
  python3 scripts/test-jiffydos.py
```

This also needs standalone VICE's `c1541` on PATH.

[c64-image]: https://store.go4retro.com/jiffydos-64-kernal-rom-overlay-image/
[drive-images]: https://store.go4retro.com/jiffydos-1541-dos-rom-overlay-image/
