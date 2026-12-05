# C64 Zig Host

A small, real-time host for the VICE libretro core. The C64 keeps running
while its LLM resident thinks. Humans watch and listen; their keyboard
and gamepad events are not forwarded to the machine.

## Current milestone

Working native host, with:

- Continuous video and queued audio through SDL2.
- Live, timestamped PNG screen capture through a Unix control socket.
- Five-second rolling PCM capture, returned as WAV with optional images.
- Scripted framebuffer observations on a bounded PPM-output worker.
- Independent key-down/key-up, timed typing, and both joystick ports.
- Per-key automatic release, bounded command queues, and status receipts.
- Physical-key typing with a C64 positional map and a Shift lead-in.
- Folder-scanned D64 catalog with persistent, protected-original copies.
- Live disk insertion/ejection and hardware-style C64 reset.
- Operator-authored JSON scenarios and timing metrics.
- Graceful window-close, SIGINT, and SIGTERM shutdown.
- Separate, bounded agent loop with configurable OpenAI-compatible APIs.
- ChatGPT-plan OAuth login using the documented public-client flow.

**Not implemented yet:** streaming, full machine-state snapshots, an
emulator-process watchdog, OS sandboxing, or production-account validation
of the new OAuth adapter.

Scripted image files use PPM. The live capture interface returns standard
PNG and WAV bytes without adding external codec dependencies.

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
arguments to `vfprintf`. All ABI declarations come from the imported C
headers.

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
- `--socket PATH`: enable the observation and live-control interface.
- `--disks DIR`: recursively scan source D64 images at startup.
- `--disk-state DIR`: persistent working copies; defaults to `state/disks`.
- `--mute`: discard playback while still measuring and capturing audio.

Every successful run writes `final.ppm` and `metrics.json`. Reusing an output
directory overwrites matching filenames. PPM is supported by common image
viewers and image-processing tools.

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

## Live screen and sound capture

Start the host with `--socket state/host.sock`. In another terminal:

```bash
# Screen plus up to two seconds of recently generated audio.
python3 scripts/capture.py --audio-ms 2000 --output captures/live

# Audio only; defaults to a three-second recent window.
python3 scripts/capture.py --listen --output captures/listen
```

The optional client saves `screen.png`, `audio.wav`, and `metadata.json` as
applicable. For an agent adapter, `capture()` returns metadata and media
bytes directly. Playback continues while a client thinks, disconnects, or
stops reading. Capture also works with `--mute`.

Media requests are `observe` and `listen`. The same socket also accepts
bounded live controls, without exposing arbitrary host paths, memory, or a
debugger interface. Recent audio is bounded to five seconds;
startup windows can be shorter. Image and audio timestamps share the host
clock, with audio start estimated from its sample duration.

See [capture protocol and client API](docs/capture-protocol.md) for wire
framing, clock semantics, bounds, permissions, and real-core checks.

## Live keyboard, joystick, disks, and reset

```bash
mkdir -p disks
# Add your .d64 collection under disks/ before starting the host.
./zig-out/bin/c64-host --socket state/host.sock --disks disks
```

The host automatically indexes the folder and creates persistent working
copies, leaving your originals untouched. In a controller process, with
`scripts/` on the import path:

```python
from controller import Controller

c = Controller("state/host.sock")
metadata, png, wav = c.observe()
# Inspect the screen and wait for READY before entering BASIC commands.
c.type('PRINT "HELLO"\n')
c.keys(down=["shift"], duration_ms=2000)
c.keys(down=["a"], duration_ms=120)
c.keys(up=["shift"])
c.keys(release_all=True)
c.joystick(2, ["right", "fire"], duration_ms=500)
for disk in c.disks():
    print(disk["id"], disk["label"])
c.reset()
```

Use `insert_disk(id)`/`eject_disk()` to choose media. Discover files inside
an image through the C64. `reset()` clears input and stale media, preserves
the disk/eject state, and loses unsaved RAM; it cannot recover a hung core.

Commands acknowledge acceptance separately from main-thread application.
The SDK waits for application by default and never automatically retries
mutations. Typing completion is not BASIC command completion: load/save can
continue afterward. Observe pixels before issuing dependent commands.

See [live control semantics, protocol, and SDK](docs/live-controls.md).

## Resident agent

Install the Pi SDK resident (Node.js 22.19 or newer):

```bash
npm ci
npm run agent -- login --provider openai
npm run agent -- models --provider openai
./scripts/c64-pi --model openai/MODEL_ID --thinking medium
```

`c64-pi` opens stock Pi's editor and conversation UI with a C64-only tool
set. Enter a task, let it finish, then enter the next one in the same
conversation. `--continue`, `--resume`, `--session ID`, `--print`, `/new`,
`/reload`, and other normal Pi controls keep their usual meaning; no custom
input loop wraps them. `npm run agent -- run ...` is the same launcher.

It automatically starts the built `c64-host` if necessary, or connects to an
existing host without resetting it. Ctrl+C stops the task/Pi but leaves the
C64 running; close its window to stop the computer. Startup prints its PID,
profile prompt, and private log location. Use `--attach` for connect-only
mode. `--disks DIR`, `--disk-state DIR`, and `--mute` apply to newly started
hosts only. Add disk images before host startup. `--verbose` shows C64 tool
calls/results; thinking is visible by default (`--no-thinking` hides it).

Choose a model ID from your account's catalog. Sign-in authorizes eligible
ChatGPT-plan usage, not a separately billed API key. Real account eligibility
and inference need account-specific validation. Pi handles authentication in a
separate resident directory; credentials are not copied from your coding Pi.

For API-token providers, configure `--base-url`, `--model`, and `--token-env`;
Chat Completions is the default, with `--api responses` also available. The
model must support images and function calling. The resident currently sees
screenshots only; humans still hear the host's continuous audio playback.

The default character is an '80s kid discovering a C64 in the garage. Edit
`agent/prompts/garage.md`, or pass `--system-prompt FILE` to replace it.
`--task` (or a trailing prompt) is optional; without it, Pi's editor waits
for a task. The same conversation then keeps accepting further tasks.

Give the character a couple of books to consult:

```bash
npm run agent -- manuals fetch users-guide
npm run agent -- manuals fetch programmers-reference
```

These are historical manual transcriptions from the Zimmers archive, cached
under ignored `state/manuals/`, not MIT-licensed project content. The model
can list, search, and read bounded excerpts from those books, not browse the
web or read arbitrary files.

See [agent setup, authentication, tools, budgets, and tests](docs/agent-harness.md).
This is configuration/capability isolation, not an OS sandbox; set explicit
budgets before unattended use.

## Scripted disk persistence

Use `c1541` from standalone VICE to create a fresh local test disk. Do not
format over an existing disk you want to keep. The save scenario expects a
disk without a file named HELLO.

```bash
mkdir -p state
# Refuse to overwrite an existing image.
test ! -e state/scratch.d64 && \
  c1541 -format 'SCRATCH,01' d64 state/scratch.d64

./zig-out/bin/c64-host --script examples/disk-save.json \
  --seconds 21 --output captures/disk-save

# A new process reloads and runs the program saved by the previous one.
./zig-out/bin/c64-host --script examples/disk-load.json \
  --seconds 25 --output captures/disk-load

# A protected write must report drive error 26 and leave the image unchanged.
sha256sum state/scratch.d64 > state/disk-before.sha
./zig-out/bin/c64-host --script examples/disk-readonly.json \
  --seconds 24 --output captures/disk-readonly
sha256sum -c state/disk-before.sha
```

Expected screen output: `PERSISTENT DISK` after loading/running and
`26 WRITE PROTECT ON` after the protected write attempt.

## Scenarios and scheduling

The JSON scenarios describe timed input, disk operations, and observations.
Observation filenames use `.ppm`. Long JSON text payloads are kept intact
rather than changing test input to satisfy source formatting.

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
agent adapter -> Unix socket -> socket worker -> replies / PNG / WAV
                                     |
                    bounded command queue + capture mailbox
                                     |
                             emulation thread
                               VICE core
                                  |
                        video + audio callbacks
                           /                \
                      SDL output     latest pixels + PCM ring
                                           |
                                    scripted PPM worker
```

All core functions run on one thread. Workers receive owned pixel/PCM
copies and never call the core. Socket I/O and media encoding run outside
the emulation thread. SDL processes window lifecycle only; no human input
is injected.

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
- `src/capture.zig`: bounded capture mailbox and Unix-socket server.
- `src/protocol.zig`: request schema and per-operation field validation.
- `src/live.zig`: command queue, status receipts, main-thread dispatch.
- `src/input.zig`: per-key deadlines and physical typing/joystick timing.
- `src/disks.zig`: startup catalog, persistent copies, and collection lock.
- `src/audio.zig`: rolling stereo PCM windows and WAV encoding.
- `src/png.zig`: dependency-free RGB PNG encoding.
- `scripts/capture.py`: optional standard-library client and CLI.
- `scripts/test-capture.py`: real-core capture integration checks.
- `scripts/controller.py`: optional controller SDK, without automatic retries.
- `scripts/test-controls.py`: real-core input, reset, and disk checks.
- `src/main.zig`: CLI, pacing, lifecycle, controller adapter, metrics.
- `src/log_bridge.c`: the small native variadic logging adapter.

Code is kept within 80 display columns, with workflow comments and blank
lines separating logical stages. See `AGENTS.md` and `scripts/check-style.sh`.

[Architecture and next milestones](docs/architecture.md) ·
[Local verification results](docs/results.md)

## License

Project-owned code and documentation are licensed under the
[MIT License](LICENSE).
Dependencies and machine assets retain their own licenses. In particular,
VICE is GPL-licensed; distributing a host/core combination is not covered
by MIT alone. ROM rights must also be checked separately.

See [third-party notices and distribution guidance](THIRD_PARTY_NOTICES.md).
