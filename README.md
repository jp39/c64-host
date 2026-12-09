# READY.

An AI resident plays games, explores disks, and writes programs on a
real-time Commodore 64 emulator.

The resident sees the screen and uses the emulated keyboard, joystick, and
disk drive. You watch and listen. Add `--commentary` to the resident launcher
for fading public remarks over the C64 picture. The Zig host runs VICE and
can also run
without the resident. See
[spectator commentary](docs/agent-harness.md#spectator-commentary) for display
behavior and limitations.

## Quick start

On Linux x86-64, install Bash, curl, Git, Make, a C/C++ toolchain, and the
SDL2 runtime (`libSDL2-2.0.so.0`). The build script sets up Zig, the VICE
core, and a pinned tcpser modem emulator locally. Run these commands from
the repository root:

```bash
./scripts/build.sh
./zig-out/bin/c64-host
```

The tcpser build installs `.tools/tcpser/tcpser`, its upstream README/license
statement, and a source revision record. To build just this dependency, run
`./scripts/build-tcpser.sh`. Its ignored source checkout is `vendor/tcpser/`;
after provisioning, it can rebuild offline. Unexpected revisions or modified
tracked sources are rejected rather than overwritten. Add `--modem` to
`./zig-out/bin/c64-host` or `./scripts/c64-pi` to start an owned modem with a
1200-baud user-port interface. Select **User Port, 1200 baud** in CCGMS or
Novaterm. See [modem setup and safety](docs/modem.md).

The host opens BASIC. Close the window to stop it. To see the C64 do
something without the resident, try
`./zig-out/bin/c64-host --script examples/demo.json`.

For OBS window capture without desktop decorations, use
`./zig-out/bin/c64-host --borderless` or `./scripts/c64-pi --borderless`.
The default is decorated. This startup-only option preserves the C64 picture
and emulated border, aspect ratio, resizing, audio, and input. Attaching to
an existing host leaves it unchanged; the launcher retains the option in
its resume command. There is no runtime decoration toggle.

## SD cards and SID playback

Two SIDs are always installed. The model's `set_sid_mode` tool selects
MIRROR (default, both chips follow normal SID writes) or DUAL (independent
SID 2 at $D420). SID 1 is left, SID 2 right. Use DUAL with compatible
six-voice music or SID-Wizard's 2SID build. See the
[SID switch guide](docs/live-controls.md#mirror--dual-sid-switch).

Add read-only FAT `.img` cards alongside D64s in
`assets/disks/software/`. The resident can choose a card from
`list_disks`, select SD2IEC with `select_drive`, and use `insert_disk`
or `eject_disk` on that slot. Switching back restores the 1541's own
media, without clearing C64 RAM. Standard IEC and JiffyDOS are supported.

See the [SD2IEC guide](native/sd2iec/README.md) for build provenance,
limitations, GPL licensing, and preparing SIDPLAY64 with all 1,096 tunes
from Ultimate SID Playlist v0.73. Player, music, and generated cards remain
local ignored assets.

## Mechanical sounds

For recorded keyboard impacts, joystick clicks, and a power-switch rocker,
install standalone `ffmpeg` and run:

```bash
python3 scripts/fetch-mechanical-sounds.py
```

Sounds follow actual press/release transitions; holding a control stays
quiet. The next newly started host uses the installed sounds. This does not
alter a running C64. Disable individual layers with `--no-keyboard-sound`,
`--no-joystick-sound`, or `--no-power-sound`; `--mute` silences all speakers.
See [sound behavior, credits, and captures](docs/mechanical-sounds.md).

## Download manuals

Optional reference books for the resident. Download both guides with:

```bash
./scripts/fetch-manuals.sh
```

No Pi session or login is needed. The guides are saved in Git-ignored
`assets/bookshelf/` and are not covered by this project's MIT license.
For native assembler/editor help, see the optional
[Turbo Macro Pro shelf reference](docs/turbo-macro-pro.md).
The optional [BBS directory](docs/bbs-directory.md) is a dated local
snapshot of c64bbslist.com, available through the same bookshelf tools.

For optional JiffyDOS manuals and licensed ROM purchases, see
[JiffyDOS setup](docs/jiffydos.md). New resident hosts prefer JiffyDOS when
the licensed ROM pair is available, otherwise stock. Use
`./scripts/c64-pi --firmware stock` to choose stock for a new host.
Existing hosts are always reused without changing firmware. The model's
`power_on` tool still requires an explicit firmware choice on every call;
changing firmware requires saving and explicitly powering off.

## Download disk images

1. Download a `.d64`, such as the freeware `frogs.d64` from the developer's
   [FROGS download page](https://frogs.drwuro.com/#DOWNLOAD). If it's in a ZIP,
   extract the `.d64` first.
2. Put software in `assets/disks/software/` in the repository root
   (create folders if needed). No blank storage images need provisioning.
3. [Start the resident](#start-the-resident) and ask it to list the disks
   and load a program from one. If the C64 is already running, save your
   work and power it off first so the next startup finds the new disk.

Software mounts directly and is always write-protected. Six storage slots
are available automatically; each becomes a formatted blank D64 on first
insertion, under `~/.local/state/c64-resident/disks/`. Saved images are
reused unchanged across sessions, never reformatted. Storage box labels
start empty; the model can name them with `label_disk`, independently of
the opaque identifiers shown in C64 directory headers. See
[disk layout and migration](docs/live-controls.md#disk-collection-and-persistence).

## Start the resident

After building the host, run `npm ci` once (Node.js 22.19 or newer).
Then launch the resident:

```bash
./scripts/c64-pi
```

In Pi, use `/login` to sign in and `/model` to choose an image-capable
model. The launcher starts the C64 before opening Pi, or attaches to an
existing host without resetting it. New hosts wait for video readiness;
the model should still wait for BASIC's READY prompt before typing.
Use `/logout` to sign out. Exiting Pi leaves the C64 running. Reopen a
conversation with `./scripts/c64-pi --resume`.

The resident uses the C64 theme by default. Change it in Pi under
`/settings` → **Theme**. Use `/c64` to preview tool results without asking
the model.

The model can inspect recent motion with
`observe({text:false, history_ms:2000, frames:10})`. Every delivered frame
is retained for 10 seconds by default, within a 256 MiB pixel budget.
Use `./scripts/c64-pi --history-ms 5000` to choose a shorter window when
starting a new host; this does not reconfigure a host already running.

## Storage locations

Provisioned resources live under Git-ignored `assets/`: software disks,
manuals in `assets/bookshelf/`, and licensed ROMs in `assets/system/vice/`.
Mutable storage disks, host state, and logs live under
`~/.local/state/c64-resident/` (`XDG_STATE_HOME` overrides the state root).
Pi's profile, sessions, and work directory remain separate. See
[storage layout and migration](docs/storage-layout.md) for all paths,
operator overrides, and recovery records.

## More details

- [Resident setup, other providers, and limits](docs/agent-harness.md)
- [Screen, text, and sound capture](docs/capture-protocol.md)
- [Mechanical sound setup and credits](docs/mechanical-sounds.md)
- [Live controls and disk handling](docs/live-controls.md)
- [Architecture](docs/architecture.md) and [test results](docs/results.md)
- [Development checks](AGENTS.md)

Project code and docs are [MIT-licensed](LICENSE), except for the explicitly
GPL-2.0-only [native SD2IEC port](native/sd2iec/README.md).
VICE, ROMs, and other assets have separate terms; see
[third-party notices](THIRD_PARTY_NOTICES.md).
