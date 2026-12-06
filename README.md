# READY.

An AI resident plays games, explores disks, and writes programs on a
real-time Commodore 64 emulator.

The resident sees the screen and uses the emulated keyboard, joystick, and
disk drive. You watch and listen. The Zig host runs VICE and can also run
without the resident.

## Quick start

On Linux x86-64, install Bash, curl, Git, Make, a C/C++ toolchain, and the
SDL2 runtime (`libSDL2-2.0.so.0`). The build script sets up Zig and the VICE
core locally. Run these commands from the repository root:

```bash
./scripts/build.sh
./zig-out/bin/c64-host
```

This opens BASIC. Close the window to stop it. To see the C64 do something
without the resident, try `./zig-out/bin/c64-host --script examples/demo.json`.

## Download manuals

Optional reference books for the resident. Download both guides with:

```bash
./scripts/fetch-manuals.sh
```

No Pi session or login is needed. The guides are saved in Git-ignored
`state/manuals/` and are not covered by this project's MIT license.

For optional JiffyDOS manuals and licensed ROM purchases, see
[JiffyDOS setup](docs/jiffydos.md). Once the licensed ROMs are installed,
the model must choose `firmware: "stock"` or `firmware: "jiffydos"` on every
power-on call. There is no resident startup default. Changing firmware
requires saving and explicitly powering off.

## Download disk images

1. Download a `.d64`, such as the freeware `frogs.d64` from the developer's
   [FROGS download page](https://frogs.drwuro.com/#DOWNLOAD). If it's in a ZIP,
   extract the `.d64` first.
2. Put it in `disks/` in the repository root (create the folder if needed).
3. [Start the resident](#start-the-resident) and ask it to power on, list
   the disks, and load a program from one. If the C64 is already running,
   power it off first so the next power-on finds the new disk.

The host uses working copies, not your original images. If you start the
host directly, pass `--disks disks` to make the images available.

## Start the resident

After building the host, run `npm ci` once (Node.js 22.19 or newer).
Then launch the resident:

```bash
./scripts/c64-pi
```

In Pi, use `/login` to sign in and `/model` to choose an image-capable
model. The C64 starts off unless a host is already running. Ask the model
to power on when you want to use it. Use `/logout` to sign out. Exiting Pi
leaves a powered-on C64 running. Reopen a conversation with
`./scripts/c64-pi --resume`.

The resident uses the C64 theme by default. Change it in Pi under
`/settings` → **Theme**. Use `/c64` to preview tool results without asking
the model.

The model can inspect recent motion with
`observe({text:false, history_ms:2000, frames:10})`. Every delivered frame
is retained for 10 seconds by default, within a 256 MiB pixel budget.
Use `./scripts/c64-pi --history-ms 5000` to choose a shorter window when
starting a new host; this does not reconfigure a host already running.

## More details

- [Resident setup, other providers, and limits](docs/agent-harness.md)
- [Screen, text, and sound capture](docs/capture-protocol.md)
- [Live controls and disk handling](docs/live-controls.md)
- [Architecture](docs/architecture.md) and [test results](docs/results.md)
- [Development checks](AGENTS.md)

Project code and docs are [MIT-licensed](LICENSE). VICE, ROMs, and other
assets have separate terms; see [third-party notices](THIRD_PARTY_NOTICES.md).
