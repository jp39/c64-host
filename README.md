# C64 Zig Host

A small, real-time host for the VICE libretro core. The C64 keeps running
while its future LLM resident thinks. Humans watch and listen; their keyboard
and gamepad events are not forwarded to the machine.

This is a fresh repository. The Python feasibility implementation remains
untouched at `../c64-llm-harness` as a behavioral reference.

## Current milestone

Working native host, with:

- Continuous video and queued audio through SDL2.
- Direct framebuffer observations on a bounded image-output worker.
- Timed keyboard and joystick actions, including automatic release.
- Physical-key typing with a US symbolic map and a Shift lead-in.
- D64 insertion/ejection, persistence, and write protection.
- Operator-authored JSON scenarios and timing metrics.
- Graceful window-close, SIGINT, and SIGTERM shutdown.

**Not implemented yet:** the Unix-socket controller protocol, LLM integration,
streaming, snapshots of full machine state, or security sandboxing.

The first milestone uses PPM image files rather than PNG. This is lossless,
easy to inspect, and avoids adding an image-codec dependency before the live
observation protocol is settled.

## Build

Initial target: **Linux x86-64, Zig 0.15.2**. The compiler version is pinned,
not a claim that this is the latest Zig release. No global installation or
PATH change is needed.

Requirements: Bash, curl, Git, Make, a C/C++ toolchain for VICE, and the SDL2
runtime (`libSDL2-2.0.so.0`). Headers are downloaded locally, so an SDL
system development package is not required.

```bash
./scripts/bootstrap.sh
./scripts/build-core.sh
./scripts/zig build -Doptimize=ReleaseSafe
./scripts/zig build test
./scripts/check-style.sh
```

Bootstrap verifies the Zig archive and libretro header checksums. SDL and
VICE source checkouts are pinned to commits. Downloads, tools, binaries,
state, and captures stay ignored by Git.

The host is Zig except for a tiny C adapter implementing libretro's variadic
logging callback, which Zig cannot define directly. It forwards real format
arguments to `vfprintf`, rather than the Python prototype's fixed-prefix
workaround. All ABI declarations come from the imported C headers.

## Run

Run from the repository root:

```bash
# BASIC prompt until the window closes or the process receives Ctrl+C.
./zig-out/bin/c64-host

# Type and run a border animation with SID output, then stop it.
./zig-out/bin/c64-host \
  --script examples/demo.json \
  --seconds 43 \
  --output captures/demo

# Exercise physical C64 joystick ports through BASIC register reads.
./zig-out/bin/c64-host \
  --script examples/joystick.json \
  --seconds 25 --output captures/joystick
./zig-out/bin/c64-host \
  --script examples/joystick-port1.json \
  --seconds 20 --output captures/joystick-port1
```

Optional flags:

- `--core FILE`: choose a compatible libretro shared library.
- `--script FILE`: load a trusted JSON scenario before boot.
- `--seconds N`: stop after a positive, finite duration, up to one day.
- `--output DIR`: store observations and `metrics.json` here.
- `--mute`: discard playback while still measuring generated audio.

Every successful run writes `final.ppm` and `metrics.json`. Reusing an output
directory overwrites matching filenames. PPM is supported by common image
viewers and image-processing tools; no Python runtime is needed by the host.

For unattended tests:

```bash
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy \
  ./zig-out/bin/c64-host --seconds 3 --output captures/headless
```

Dummy drivers test the code path, not physical video/audio hardware.

VICE may warn that 2000, 4000, and CMDHD drive ROMs are absent. Those optional
drive types are not used in the tested C64/1541 scenarios. The local core
contains embedded machine data; check upstream code and asset licensing
before redistributing a core binary. No core binaries, ROMs, or games are
committed here.

## Disk persistence

Use `c1541` from standalone VICE to create a fresh local test disk. Do not
format over an existing disk you want to keep. The save scenario expects a
disk without a file named HELLO.

```bash
mkdir -p state
# Refuse to overwrite an existing image.
test ! -e state/feasibility.d64 && \
  c1541 -format 'FEASIBILITY,01' d64 state/feasibility.d64

./zig-out/bin/c64-host --script examples/disk-save.json \
  --seconds 21 --output captures/disk-save

# A new process reloads and runs the program saved by the previous one.
./zig-out/bin/c64-host --script examples/disk-load.json \
  --seconds 25 --output captures/disk-load

# A protected write must report drive error 26 and leave the image unchanged.
sha256sum state/feasibility.d64 > state/disk-before.sha
./zig-out/bin/c64-host --script examples/disk-readonly.json \
  --seconds 24 --output captures/disk-readonly
sha256sum -c state/disk-before.sha
```

Expected screen output: `PERSISTENT DISK` after loading/running and
`26 WRITE PROTECT ON` after the protected write attempt.

## Scenarios and scheduling

The JSON examples preserve the Python prototype's scenario structure;
observation names use `.ppm` instead of `.png`. Long JSON text payloads are
kept intact rather than changing test input to satisfy source formatting.

- `at` is seconds since the real-time loop starts, not since process launch.
- `keys` and `joystick` actions have a finite `duration_ms`, at most 60,000.
- `type` schedules physical keystrokes at 160 ms per character.
- New actions replace pending actions on their lane: keyboard, pad 0, pad 1.
- Other lanes continue independently. `release` cancels all pending input.
- Disk paths resolve relative to the scenario, through its `disks` catalog.
- `snapshot` accepts a plain `.ppm` filename under the output directory.

Scenario files and CLI paths are trusted operator inputs, **not a sandboxed
agent API**. The core itself must eventually be restricted from accessing
host resources outside its intended environment.

## Architecture

```text
future Python agent process
         |
         | Unix-socket protocol (next milestone)
         v
Zig host / emulation thread
  controller adapter -> input scheduler -> VICE core
                                           |
                           video + audio callbacks
                              /                  \
                         SDL output        owned latest frame
                                                 |
                                        bounded image worker
```

All core functions run on one thread. The image worker receives owned pixel
copies and never calls the core. SDL processes window lifecycle only; no
human input is injected.

The native loop uses the core's reported frame rate and sample rate. It does
not wait for controller activity. After a large host stall it resets the
pacing deadline instead of rushing through missed frames. Audio is primed
with about 80 ms and reset if its queue grows beyond 500 ms; adaptive
resampling is not implemented yet.

## Sources and development

- `src/core.zig`: lifecycle, capability negotiation, input and disk APIs.
- `src/viewer.zig`: dynamically loaded SDL video/audio and window lifecycle.
- `src/frame.zig`: owned frame copies and pixel conversion.
- `src/script.zig`: scenario validation and timed input scheduling.
- `src/observations.zig`: bounded asynchronous image-file output.
- `src/main.zig`: CLI, pacing, lifecycle, controller adapter, metrics.
- `src/log_bridge.c`: the small native variadic logging adapter.

Code is kept within 80 display columns, with workflow comments and blank
lines separating logical stages. See `AGENTS.md` and `scripts/check-style.sh`.

[Architecture and next milestones](docs/architecture.md) ·
[Local verification results](docs/results.md)

No project license has been selected yet. Third-party components retain
their upstream licenses.
