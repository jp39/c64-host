# C64 host

A real-time Commodore 64 machine built with Zig, the VICE libretro core,
and SDL2. It exposes bounded screen/audio capture and physical controls over
a Unix socket. It has no Pi, Hermes, provider, or model dependency.

## Build

Linux x86-64 needs Bash, curl, Git, Make, a C/C++ toolchain, and the SDL2
runtime (`libSDL2-2.0.so.0`). From this checkout:

```bash
./scripts/build.sh
./zig-out/bin/c64-host
```

Pinned dependency sources and tools remain local under ignored `vendor/`
and `.tools/`. The build installs under `zig-out/`:

- `bin/c64-host`
- `lib/c64-host/`: VICE, paired SD2IEC library, provenance records
- `share/c64-host/system/`: licensed system data and screen charset
- `share/c64-host/sounds/`: optional mechanical recordings and their notices

Keep this layout together when relocating a local installation. Adding
`zig-out/bin` to PATH, or configuring its absolute executable path in a
resident, is enough. Resources resolve from the executable, not caller cwd.
Do not distribute a built combination without reviewing all dependency and
ROM rights in [third-party notices](THIRD_PARTY_NOTICES.md).

The full build provisions the pinned core's charset. Install separately
licensed JiffyDOS ROMs under `assets/system/vice/`, then rerun the Zig build;
see [JiffyDOS](docs/jiffydos.md). Mechanical sounds are optional:

```bash
python3 scripts/fetch-mechanical-sounds.py
./scripts/zig build -Doptimize=ReleaseSafe
```

The script needs ffmpeg and preserves attribution beside recordings.
Missing optional sound banks warn; explicit invalid keyboard overrides fail.
The host never downloads resources at runtime.

## Operate independently

```bash
./zig-out/bin/c64-host --help
./zig-out/bin/c64-host --script examples/demo.json
./zig-out/bin/c64-host --socket /absolute/disposable/host.sock \
  --disks /absolute/software --storage-disks /absolute/storage \
  --system-dir /absolute/system --save-dir /absolute/saves \
  --output /absolute/captures
```

Software disks and books belong to the separate resident/scenario project.
No software catalog is selected unless `--disks` is supplied. Software is
always protected; writable slots are formatted lazily without replacing
existing images. Never point tests at saved disks or the live machine.
The historical XDG state root remains `c64-resident`; no state migration is
performed by this repository split.

`--core`, `--system-dir`, `--text-charset`, and `--sound-dir` override native
resource locations. `--commentary` and `--borderless` are opt-in.
The modem is always enabled and implemented in the host; no helper
executable is required. Connections are made only when C64 software dials.
See [modem](docs/modem.md), [storage](docs/storage-layout.md),
[controls](docs/live-controls.md),
[capture protocol](docs/capture-protocol.md), and
[architecture](docs/architecture.md). Standalone Python clients in
`scripts/` use the standard library only.

## Checks

```bash
./scripts/check-style.sh
./scripts/zig build test
./scripts/zig build -Doptimize=ReleaseSafe
python3 scripts/test-fetch-mechanical-sounds.py
```

Real-core tests require the full build; disk/text tests also need standalone
VICE's `c1541` on PATH. See [validation](docs/results.md). There is no npm
build or test dependency in this repository.

Project-owned code is MIT except explicitly GPL-2.0-only SD2IEC files.
Dependency binaries, ROMs, and sounds retain separate terms.
