# Native SD2IEC logic port

The host can replace its device-8 1541 with a read-only SD2IEC-style drive
**live, without resetting C64 RAM**. Cards are ordinary `.img` FAT images
in the software asset catalog, selected with the same `insert_disk` tool
as D64s. This reuses SD2IEC firmware logic, not an AVR/ARM CPU emulator or
VICE's file-level virtual-drive traps.

## Operator and model workflow

Build with `./scripts/build-core.sh` and the normal Zig host build.
Put FAT images alongside D64 assets under `assets/disks/software/`, or
the operator's `--disks` root. The catalog scans once at host startup.
There is no fixed-card path option, model path argument, download tool,
or host-directory backend.

The machine starts with the 1541 selected and an empty SD2IEC card slot.
When catalog cards are present, `status` reports `sd2iec_available:true`.

1. Use `list_disks`: entries still contain **only opaque ID and label**.
   IMG labels identify cards, D64 labels identify floppies.
2. Use `select_drive({drive:"sd2iec"})`.
3. Use `insert_disk({disk_id:...})` for the chosen catalog card.
4. Browse with C64 software or `LOAD "$",8` followed by `LIST`.
5. `eject_disk` empties the selected slot. Insert another catalog card to
   replace it. Card insertion/ejection restarts the card's DOS at root.
6. `select_drive({drive:"1541"})` restores the floppy equipment and its
   remembered media/eject state. SD2IEC likewise remembers its card when
   switched away from.

Wrong media for the selected equipment returns `WrongMediaForDrive`
without ejecting anything or allocating a storage floppy.
`status.state.inserted_disk_id` identifies the **selected drive's** media.
Both drives keep their media/eject intent across C64 reset; reset and
reattachment restart SD2IEC at the card root.

Switch equipment or media while drive I/O is idle, preferably at BASIC.
Software may need restarting or a directory reload to recognize a change.
This is guidance, not a software-enforced power-cycle gate.

Cards and all software assets are always write-protected, even with
`readonly:false`. Writable storage remains the six existing D64 slots.
No card is automatically created, formatted, or overwritten.

## Provision a SID library

Requirements: dosfstools (`mkfs.fat`), mtools, the downloaded official
SIDPLAY64 v1.21 archive, and Ultimate SID Playlist v0.73 archive. These
assets have their own rights; no player, music, or generated image belongs
in Git.

```sh
python3 scripts/make-sid-card.py \
  --player /path/to/sidplay64-all-versions-v1.21.zip \
  --collection /path/to/den-ultimate-sid-lista-v073.zip \
  "assets/disks/software/SD Cards/Ultimate-SID-Playlist-0.73.img"
```

The script refuses existing output, builds a 16 MiB FAT16 card, and reads
back/hash-checks every file before publishing. It includes the dedicated
`normal/sidplay64-sd2iec.prg` as `SIDPLAY64.PRG` and all 1,096 `Mod/`
tunes, preserving their song-length stamps. The collection has 26 populated
numeric/letter folders. Each fits the non-REU player's 164-entry limit.
Unique, readable filenames fit the C64's 16-byte directory field; the
ignored JSON sidecar maps them to original archive names and hashes.

On the C64, insert this card, load `"SIDPLAY64.PRG",8,1`, then `RUN`.
Six Returns accept the player's defaults. Space reads a directory;
Return opens a folder or tune; Delete goes to the parent directory.

For DJ sets, cursor navigation in the loaded directory leaves music
playing, so highlight the next tune while listening. Changing folders
(Return on a folder or Delete to its parent) or reloading with Space stops
playback; it is not background browsing. Prefer the current folder to
minimize silence, and plan any folder change before the transition.
This follows the upstream v1.21 source at revision
`aa607572dfdd09838456ca4a7033f5c97fc00a2e`:
[`keys_navigate_normal.tas`][sidplay-keys] calls `wjs_resetCia` before those
operations; [`cia_reset3.tas`][sidplay-reset] disables playback and clears
the SID registers. This is a source check, not a live continuity test.

[sidplay-keys]:
https://gitlab.com/6R6/sidplay64-reu/-/blob/aa60757/src/keys_navigate_normal.tas
[sidplay-reset]:
  https://gitlab.com/6R6/sidplay64-reu/-/blob/aa607572/src/cia_reset3.tas

## Implementation and limits

Upstream command parsing, FAT/file operations, D64 operations, the IEC
state machine, and LPC JiffyDOS protocol code compile natively. Hardware
registers, timers, sector access, interrupts, and EEPROM are replaced.

The firmware coroutine and every core call run on the emulation thread.
Hardware waits yield; no worker calls VICE. Waiting inputs are sampled at
500 ns intervals, explicit delays use nanoseconds, and the original LPC
JiffyDOS transfer tables retain 100 ns units. Execution follows C64 CIA2
bus accesses using the machine's cycle rate, not wall-clock sleeps.
This is a timing approximation, not cycle-accurate MCU emulation.

The core adapter disables the 1541 CPU and virtual/trap backend at device
8, leaves other IEC participants in the wired-AND bus, and restores the
saved drive resources on return. It does not change libretro's TDE option,
trigger a C64 reset, alter the modem adapter, or expose host paths.

The native library is loaded once from `sd2iec-host.so` beside the selected
core. Insertion reads one catalog image into owned memory, then passes
borrowed bytes to the firmware. Ejection discards pending firmware work
before releasing those bytes. Sector reads are bounded memory copies;
writes always fail. Regular, non-symlink, single-link images must have
512-byte-aligned size between 512 bytes and 128 MiB. EEPROM is volatile.
There is no sector I/O, encoding, or worker lock in firmware waits.

Polling catch-up has a fixed resume budget. Native execution failures are
sticky and stop the host through normal cleanup; uncertain mutations are
not silently retried. File operations still use upstream firmware logic,
so treat operator-provided images as trusted assets, not adversarial input.

Only **standard IEC and JiffyDOS** are supported at this stage. Other
fastloaders, arbitrary uploaded 1541 programs, SRQ/burst protocols,
simultaneous fast transfers involving other devices, FAT32, and nested
D64 use are not claimed as validated. Use the 1541 for incompatible software.

## Build provenance and validation

Evaluated upstream revision: `1.0.0atentdead0-57-ge2dd332`.

Archive: https://sd2iec.de/sd2iec-current-sources.tar.gz

Archive SHA-256:
`3ed91d11a7d157dab08a2634f7fb0beb878993c38a9a1e00d6652a6f567d8263`

The URL is mutable: retain the evaluated archive in
`.tools/sd2iec-source.tar.gz`. The build refuses a changed archive and
checks `upstream.sha256` for all reused modules/headers. Source remains
under ignored `vendor/sd2iec/`; binaries and hashes stay under ignored
`assets/cores/`. Installation replaces inodes, never overwrites mapped
libraries. The existing modem patch is applied unchanged.

```sh
python3 native/sd2iec/test-api.py assets/cores/sd2iec-host.so
python3 scripts/test-sd2iec.py
python3 scripts/test-sidplay64.py \
  "assets/disks/software/SD Cards/Ultimate-SID-Playlist-0.73.img"
```

The real-core regression uses disposable roots and ROM copies. It checks
stock/JiffyDOS loading, every byte of a 4 KiB payload, deliberate corruption,
DOS write protection, two different catalog cards, empty-slot behavior,
bidirectional equipment switching, RAM/BASIC-variable continuity, and reset
with independent media/eject intent. Card and floppy hashes remain unchanged.
Measured load times including typing: 11.59 s stock, 4.17 s JiffyDOS.

The optional SIDPLAY64 test needs operator-owned JiffyDOS ROMs and the
provisioned card. It boots the dedicated SD2IEC build, browses root and C,
loads Commando, records playback, and returns to root. It retains PNG/WAV
captures in a fresh private temporary directory for visual title/composer,
clock, and parent-directory checks. Strict text extraction can reject
active raster frames; inspect screenshots rather than assuming player
failure. A captured tune does not establish that every SID in the pack
is compatible with this C64 configuration.

## Licensing

This directory is an explicit exception to the project's MIT default:

- C port, headers, and `patches/vice-host-sd2iec.patch`: **GPL-2.0-only**.
- Build scripts, tests, and this document: MIT.
- `COPYING` contains GPLv2. Reused upstream source retains its original
  notices, including the FAT implementation's notices; it is not relicensed.
- VICE is GPL-2.0-or-later; this combination uses GPLv2, compatible with
  SD2IEC's GPL-2.0-only requirement.

These boundaries do not by themselves resolve every obligation for
distributing a combined host/core. Review the complete distribution and
provide corresponding source, build scripts, and dependency notices before
packaging it. ROMs and music retain separate terms.
