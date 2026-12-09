# Live controller interface

## Start a controllable host

```bash
mkdir -p /absolute/software
# Storage images are created lazily in XDG state, not the software root.
host_state="${XDG_STATE_HOME:-$HOME/.local/state}/c64-resident"
mkdir -p "$host_state"
./zig-out/bin/c64-host --socket "$host_state/host.sock" \
  --disks /absolute/software
```

The host scans the explicit `--disks DIR` catalog once at startup.
Every image there is forced read-only regardless of its relative filename
or client flags.
Six fixed writable storage slots are advertised separately. Their D64s
live under XDG state `disks/` and are formatted only on first insertion.
Listing the catalog creates no images. Existing storage is reused directly;
no copies or overlays are made.

The model sees only IDs and box labels, not write-protection status,
host paths, image allocation, or files inside disk images. Storage labels
start null and can be changed with `label_disk`; software labels remain
relative filenames. Protection is enforced internally. `readonly:true`
can add protection for storage, but `readonly:false` cannot remove software
protection. Make software files OS-read-only too for defense in depth.
The provisioned `assets/` directory is ignored by Git. Runtime state
lives outside the repository; see [storage layout](storage-layout.md). Keep
private assets outside version control when choosing other paths.

## SD2IEC cards and live equipment replacement

The software catalog also accepts read-only `.img` FAT card images. Put
them alongside D64s in the operator-selected software catalog before host
startup. Listings still expose only opaque IDs and labels; no host paths
or protection/allocation metadata are added.

When `status()["sd2iec_available"]` is true, use `select_drive("sd2iec")`
then `insert_disk(card_id)`. D64s require `select_drive("1541")`.
Wrong media for the selected equipment is rejected before changing media.
`eject_disk()` affects the selected drive's slot. Both drives remember
their own media/eject state across equipment switches and C64 resets.
`inserted_disk_id` always describes the currently selected drive.

Equipment switching keeps C64 RAM running; it does not enforce a power
cycle. Switch while I/O is idle, preferably at BASIC, and restart software
if it does not recognize the replacement. Standard IEC and JiffyDOS work;
other fastloaders and arbitrary 1541 programs require the 1541. Cards are
always write-protected and never automatically formatted. See the
[SD2IEC guide](../native/sd2iec/README.md) for builds, limits, and provisioning
the complete SIDPLAY64 music card.

## MIRROR / DUAL SID switch

Two same-model SIDs stay installed, with SID 1 on the left and SID 2 on
the right. Power-on defaults to MIRROR; C64 reset preserves the switch.
Use `set_sid_mode(mode="mirror")` or `set_sid_mode(mode="dual")` in the
Python SDK, or the model's `set_sid_mode` tool. Status reports `sid_mode`
and `sid2_address` (54304, hexadecimal $D420).

| CPU access | MIRROR | DUAL |
| --- | --- | --- |
| Write $D400-$D41F | Both chips | SID 1 |
| Write $D420-$D43F | Both chips (stock SID alias) | SID 2 |
| Write other SID aliases through $D7FF | Both chips | SID 1 |
| Read $D400-$D41F | SID 1 | SID 1 |
| Read $D420-$D43F | SID 1 | SID 2 |

The switch changes future register routing only. It never copies register
state, resets a chip, changes audio wiring, or takes over keyboard/joystick
input. Both modes use stereo PCM; mirrored music may be effectively mono.
Switching during playback is allowed without a hard block. Prefer stopping,
switching, and restarting: clicks and temporarily inconsistent voices are
possible, and oscillators/envelopes need not immediately match afterward.

For six-voice music, use DUAL and configure software for SID 2 at $D420.
SID-Wizard's dedicated `sid-wizard-2sid` editor and `sid-maker-2sid`
exporter support this address. The normal three-voice editor does not gain
voices from the switch. Existing multi-SID tunes at other addresses need
player relocation support; three-SID tunes exceed the installed hardware.

Build the patched core with `./scripts/build-core.sh` before using the
updated host; an older core without the SID adapter is rejected at load.
The narrow adapter is project-owned MIT code; the VICE routing patch and
combined core remain subject to VICE's separate GPL terms.

Run `python3 scripts/test-sid-switch.py` after building the host and core
for disposable-host checks of aliases, reads, channel routing, mid-tone
transitions, and reset persistence. No existing disks are used or changed.

## Controller SDK

The optional SDK uses only the Python 3 standard library:

```python
# With scripts/ on the Python import path:
from controller import Controller

c = Controller()  # Shared XDG default; explicit socket paths also work.
metadata, png, wav = c.observe(audio_ms=2000)

# First inspect the screen and wait for BASIC's READY prompt.
c.type('PRINT "HELLO"\n')
c.keys(down=["shift"], duration_ms=2000)
c.keys(down=["a"], duration_ms=120)
c.keys(up=["shift"])
c.keys(release_all=True)
c.joystick(2, ["right", "fire"], duration_ms=500)
c.joystick(2, [])  # Neutralize this port early.

available = c.disks()
if available:
    c.insert_disk(available[0]["id"])
    # Discover its files through the C64, not through a host-side listing.
    c.type('LOAD "$",8\n')
    # Observe until loading finishes before typing LIST.

c.reset()  # Hardware-style reset; unsaved RAM is lost.
```

For example, set `PYTHONPATH=scripts` when running your agent program from
the project root. This standalone Python client has no model-provider
integration; the resident uses the TypeScript controller. `observe()` and
`listen()` return metadata, PNG bytes, and WAV bytes; absent payloads are
empty byte strings. See the [media protocol](capture-protocol.md).

Mutating SDK methods wait for application by default. `type()` additionally
waits until automated typing stops; `type(text, wait=False)` returns an
acceptance receipt immediately. You can poll `command_status()` or call
`wait_applied()` with its `command_id`, then inspect `status()["typing"]`.
The SDK is intended for one controlling agent, not concurrent use of one
SDK object from multiple threads.

**Typing finished does not mean the C64 command finished.** Loading, saving,
and a running program can continue afterward. Observe the actual screen
and wait for READY or the expected game state before sending more text.
A competing manual key command can also stop typing before all text is sent.

## Wire protocol

This extends version 1 of the capture socket. Framing is unchanged: one
LF-terminated JSON request of at most 1024 bytes including LF, followed by
a four-byte big-endian header length, JSON header, optional media, and EOF.
Headers may be up to 256 KiB for catalog responses. All operations retain
the numeric request `id`. Unknown or operation-inappropriate fields fail.

Mutations require a separate `command_id`: exactly 32 lowercase hexadecimal
characters, normally generated with `uuid.uuid4().hex`. Request IDs correlate
connections; command IDs identify actions across status queries and retries.

### Independent keyboard events

```json
{
  "id": 1,
  "op": "keys",
  "command_id": "11111111111111111111111111111111",
  "down": ["shift"],
  "duration_ms": 2000
}
```

- `down`: press these keys, leaving unrelated held keys unchanged.
- `up`: release these keys, leaving unrelated held keys unchanged.
- `duration_ms`: required when `down` is nonempty; integer 1 through 60,000.
  Each pressed key gets its own deadline starting when the command applies.
- Renewing a held key replaces its deadline, without an obsolete release.
- `release_all: true`: release all keyboard keys and cancel typing. Do not
  combine it with nonempty `down`/`up` or a duration. Joysticks are unaffected.
- Maximum 16 names per list. A key cannot appear in both `down` and `up`.
- Manual keyboard commands cancel active automated typing. They do not
  cancel unrelated manually held keys unless `release_all` is requested.

Names select PC key symbols in libretro's C64 positional map, plus
`return`, `runstop`, `restore`, `delete`, `home`, arrow directions, `shift`,
`commodore`, `ctrl`, `space`, and `f1` through `f8`. Use lowercase alias names.
For example, `;` presses C64 `:`, and `\` presses C64 `=`. The `ctrl`
and `commodore` aliases select the corresponding C64 keys, not PC labels.
`keys` is physical control, not character injection; use `type` for text and
punctuation with the proper Shift lead-in. The SDK supplies a default 1000 ms
hold for `keys(down=...)`; the wire protocol requires an explicit duration.
For manual modifier chords, press the modifier first, wait briefly, then
press the other key while keeping the modifier held. `type` handles its
own Shift lead-in automatically.
There is no model-facing global `release` operation.

### Other mutations

Every operation below also requires `id` and `command_id`:

| Operation | Parameters | Meaning |
| --- | --- | --- |
| `type` | `text` | Type 1–256 ASCII bytes through physical key events. |
| `joystick` | `port`, `buttons`, `duration_ms` | Hold controls on port 1 or 2. |
| `insert_disk` | `disk_id`, optional `readonly` | Insert matching media. |
| `select_drive` | `drive` | Select `1541` or `sd2iec` at device 8. |
| `set_sid_mode` | `mode` | Select `mirror` or `dual`; no playback block. |
| `label_disk` | `disk_id`, `label` | Change a storage box sticker; empty clears. |
| `eject_disk` | None | Eject the selected drive's media. |
| `reset` | None | Reset the emulated computer, not the host process. |

Text supports printable ASCII and CR/LF, not arbitrary Unicode or clipboard
paste. Typing starts from a neutral keyboard, uses a Shift lead-in, and takes
approximately 160 ms per character. Host stalls stretch transitions rather
than replaying multiple physical transitions in a single frame.

Joystick buttons are `up`, `down`, `left`, `right`, and `fire`. Diagonals are
allowed; opposing directions are rejected. Nonempty buttons require an
integer duration from 1 through 60,000 ms. Empty `buttons: []` immediately
neutralizes only that port and must omit duration. The SDK supplies a 1000 ms
default for nonempty buttons. Physical port 2 maps to libretro pad 0.

### Power-off

`power_off` takes `id` and `target_pid` (the `host_pid` from `status`).
A PID mismatch returns `HostChanged` without stopping anything. A successful
response acknowledges the request; it does not prove shutdown is complete.
The host stops emulation, cleans up VICE and releases the disk collection
lock before removing its socket. The resident waits for removal of the
original socket, and reports uncertainty if the socket changes or remains
after its deadline. It does not send signals to PIDs from the socket.

### Queries and receipts

- `list_disks`: returns `disks`, an array of `{id, label}` objects only.
  Storage labels are null until assigned; software labels are filenames.
  Query responses own a snapshot of mutable labels, never a borrowed
  buffer that can change during socket transmission.
- `command_status`: requires `command_id`; returns the retained receipt.
- `status`: returns `state` with `now_ns`, `epoch`, `typing`, `drive`,
  `sd2iec_available`, `inserted_disk_id` (the selected drive's media),
  `sid_mode` (`mirror` or `dual`), and `sid2_address` (54304).
  This is host controller state, not emulator memory.
  The response also includes the native `host_pid` and `firmware`
  (`stock` or `jiffydos`) outside `state`. Older hosts may omit firmware.
  A null disk ID can also mean media inserted by a trusted operator scenario,
  rather than through the live catalog.

An accepted mutation has a response like:

```json
{
  "version": 1,
  "id": 1,
  "ok": true,
  "command_id": "11111111111111111111111111111111",
  "command": {"status": "accepted", "applied_ns": null, "error": null}
}
```

Other media/header fields are null on these responses. Poll the command ID:

- `accepted`: validated and queued; it has not yet been applied.
- `applied`: native changes were issued or typing was started. Not a claim
  that the C64 finished reacting, or that a typing sequence cannot be canceled.
- `failed`: application failed; inspect `command.error`. Native operations
  are not transactional and may have partial effects.

`applied_ns` is the host-clock time the main thread began the successful
application or failed attempt. `ok: true` on a status response means the
query succeeded; the command inside it can still have status `failed`.

The pending FIFO is bounded to 32 commands. The main thread applies at most
one command per frame, allowing separate up/down events separate keyboard
scans. Accepted commands do not depend on their connection remaining open.
Keyboard expiry and typing/joystick timing run before attempting a receipt
lock, so socket clients cannot prevent local releases. A full queue returns
`CommandQueueFull` without accepting the command.

The host retains 128 receipts. Repeating a retained command ID with the same
normalized command returns its receipt without executing again. Different
contents yield `CommandIdConflict`. Unapplied commands are never evicted.
Terminal receipts are evicted oldest-first and then yield `UnknownCommand`.
This is bounded deduplication, not durable exactly-once execution: reusing an
evicted ID or restarting the host can execute it again. The SDK never retries
a mutation automatically. On ambiguous transport failure, `CommandUncertain`
contains the command ID to investigate. An unknown ID is not proof that the
action never happened.

A single worker serves socket clients. A stalled capture client can delay
another request, including control acceptance, until its two-second deadline;
it cannot pause emulation or input expiry. A core call itself can still hang.

## Disk collection and persistence

Initial support is D64 only, including common 35/40/42-track sizes with or
without error bytes. The scan is recursive, skips symlinks, ignores other
extensions, and rejects unsupported/malformed D64 sizes. Limits are 128
images and 256-byte UTF-8 relative labels without control characters.
New files become available on the next host launch, not through a live scan.

Storage IDs are fixed opaque identities. Their filenames are exactly
`<id>.d64`, with box labels in `<id>.d64.label`; they are not content hashes
and do not change with writes or relabelling. Software IDs are SHA-256
hashes of `software/` plus the relative filename. Moving either root keeps
IDs stable. Renaming software changes its identity; list disks again after
layout migrations rather than reusing stale IDs.

Images must be regular files of the expected size. Software symlink entries
and directories are skipped; unsafe existing storage slots and hard-linked
images are rejected. Scanning never overwrites, repairs, formats, or copies
a disk. The host holds `.lock` in each root until VICE stops; two cooperating
hosts cannot share either root. Keep both operator-owned and private: path
races and crash consistency are not solved by advisory locks.

Software is always protected by VICE through the native catalog policy.
`readonly:true` adds the same protection to a storage disk. To restore a
backup or provision writable software, stop the host and put the image at
one of the fixed storage filenames; never disable software protection.
Storage disks are the actual saved data. Back them up like user documents.
See [slot names and lazy creation](storage-layout.md#storage-slots).

### Migrating the old working-copy layout

`--disk-state` is removed and rejected by both launchers. Before upgrading,
save your work and stop the host. For each old catalog image, its working
copy key was SHA-256(relative path + NUL + original file bytes). Inspect
those files before moving anything: modified working copies contain saves.
Preserve the latest storage images in XDG state `disks/`, using the fixed
slot filenames, and put software in the explicit `--disks` root.
Keep modified
software and unmatched old copies backed up until identified.
Verify hashes and saved disk directories, then remove only confirmed
redundant working copies. Never replace a saved disk with its blank source.

The local installation was migrated with a checksum manifest and a small
backup of superseded blank source disks in the XDG state `migrations/`
directory (see [storage layout](storage-layout.md)). Those are
one-time recovery records, not an active working-copy directory.

## Reset and ownership

`reset` clears all held input and pending automated typing, flushes queued
SDL audio and recent PCM, clears video history, and increments `epoch`.
Captures include that epoch; image sequence numbers remain increasing across
reset. The host clock and command IDs do not reset.

The pinned VICE core defers its power-cycle/autostart reset to a frame end.
Autostart is disabled by the host. The host suppresses the first two frames'
media and preserves eject intent, avoiding stale captures/audio and unwanted
reinsertion of an ejected image. Observe may briefly return `NoVideoFrame`
or `NoAudioSamples`; a reset acknowledgment is not a boot-complete event.

Reset preserves the inserted disk and its protection setting, or
keeps the drive ejected if it was ejected. It does not roll back disk writes,
restore machine snapshots, or restart the host. Unsaved RAM is lost. Reset
or ejection during a write can corrupt a storage disk; observe disk activity
and READY where appropriate. Software remains protected; storage retains\nits changes.

A hung C64 program can be reset. A core stuck inside `retro_run` cannot
process a queued reset; that needs operator-level host recovery or a future
watchdog. No model-facing host-restart or arbitrary-path API is exposed.

Box labelling and SID switching do not take over physical controls. On the
first other live mutation, pending scenario input and disk actions are
canceled and controls are released. Operator snapshots and timed quit remain.
Already-running C64 programs and inserted media are not implicitly stopped.
Subsequent live commands run FIFO; a reset does not discard commands queued
after it. For an agent session, normally omit `--script` entirely.
