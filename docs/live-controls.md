# Live controller interface

## Start a controllable host

```bash
mkdir -p disks state
# Put your legally obtained .d64 images in disks/ or its subdirectories.
./zig-out/bin/c64-host --socket state/host.sock --disks disks
```

The host scans the source folder once at startup. No manually maintained
catalog is needed. It copies supported images into `state/disks/` before
emulation starts, reusing existing working copies on later launches.
Use `--disk-state DIR` to choose another working collection.

The host opens only working copies in VICE, never the supplied originals.
The model sees IDs and relative filename labels, not absolute paths or files
inside disk images. The default `disks/` and all `state/` files are ignored
by Git. Keep private assets outside version control when choosing other paths.

## Controller SDK

The optional SDK uses only the Python 3 standard library:

```python
# With scripts/ on the Python import path:
from controller import Controller

c = Controller("state/host.sock")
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
| `insert_disk` | `disk_id`, optional `readonly` | Insert a catalog working copy. |
| `eject_disk` | None | Eject the current disk without deleting it. |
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

- `list_disks`: returns `disks`, an array of `{id, label}` objects.
- `command_status`: requires `command_id`; returns the retained receipt.
- `status`: returns `state` with `now_ns`, `epoch`, `typing`, and
  `inserted_disk_id`. This is host controller state, not emulator memory.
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

IDs are SHA-256 hashes of relative filenames. Copy names also incorporate
the original image contents. IDs survive moving the collection, provided
relative names remain the same. Renaming a file creates a new identity.
Replacing original contents creates a new working copy; older saved copies
are preserved, not silently overwritten or migrated.

Initial copies are published by atomic rename. Existing working copies
must be regular files of the expected size; symlink or truncated copies
are rejected, not repaired over your saves. The host holds an advisory lock
on the working collection until VICE is stopped. Two cooperating hosts
cannot use the same working directory simultaneously.

Source and working directories must not overlap. Keep both operator-owned
and private if other local users are untrusted. Filesystem race protection
and disk write crash consistency are not equivalent to a full OS sandbox.
`readonly: true` asks VICE to protect the working copy; originals are protected
by never mounting them regardless of this flag.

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

Reset preserves the inserted working disk and its protection setting, or
keeps the drive ejected if it was ejected. It does not roll back disk writes,
restore machine snapshots, or restart the host. Unsaved RAM is lost. Reset
or ejection during a write can corrupt a working disk; observe disk activity
and READY where appropriate. Supplied originals remain untouched.

A hung C64 program can be reset. A core stuck inside `retro_run` cannot
process a queued reset; that needs operator-level host recovery or a future
watchdog. No model-facing host-restart or arbitrary-path API is exposed.

On the first live mutation, pending scenario input and disk actions are
canceled and controls are released. Operator snapshots and timed quit remain.
Already-running C64 programs and inserted media are not implicitly stopped.
Subsequent live commands run FIFO; a reset does not discard commands queued
after it. For an agent session, normally omit `--script` entirely.
