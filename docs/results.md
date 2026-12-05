# Native-host verification

## Environment

- Linux x86-64 on this computer.
- Zig 0.15.2; executable built with ReleaseSafe.
- VICE libretro x64sc 3.10, independently built in this repository.
- VICE revision: `9dba3735d988a857a596cabcc0281ad20bcc90e4`.
- SDL header revision: `5d249570393f7a37e037abf22cd6012a4cc56a71`.
- Installed SDL2 runtime loaded dynamically.
- Core-reported timing: 50.124542 fps and 48,000 Hz stereo audio.

The VICE core was built from the pinned source using the repository's build
script. The host loads that core through its libretro interface.

## Real-core scenarios

### Animation, sound, and keyboard

`examples/demo.json`, 43.00 seconds, actual window and audio device:

| Measurement | Result |
| --- | ---: |
| Core run calls / video frames | 2,142 |
| Effective fps, including startup | 49.808 |
| Median frame interval | 19.950 ms |
| 95th-percentile frame interval | 19.972 ms |
| 95th-percentile loop work | 2.753 ms |
| Largest frame delay | ~291 ms, during startup |
| Frames over a frame behind schedule | 1 |
| Observed audio-queue underrun episodes | 0 |
| Audio-queue resets | 0 |
| Image observations written | 5 |

Inspected frames show the typed BASIC program running with changing border
colors, followed by RUN/STOP and a return to READY. The SID received the
scripted configuration, nonzero samples were generated, and SDL accepted
queued playback without measured queue starvation.

These are scheduling and queue measurements, not an independent recording
of physical audio quality or a benchmark against other implementations.

### Joysticks

Post-cleanup real-device runs:

- Combined joystick scenario: 25.00 seconds, median interval 19.950 ms,
  zero observed audio underruns.
- Dedicated port-1 scenario: 20.00 seconds, median interval 19.950 ms,
  zero observed audio underruns.

Inspected BASIC register-read output:

- Port 2, right + fire: low five bits read 7 instead of neutral 31.
- Port 1, left: low five bits read 27 instead of neutral 31.
- Timed controls expired; no controller action was required to release them.

Diagonals and actual games remain untested.

### Disks

A fresh D64 image was created locally for the persistence tests.

1. Inserted the image through libretro's disk interface.
2. Typed and saved a BASIC program as HELLO.
3. Ejected and exited normally.
4. Started a new host process, inserted the same image, loaded and listed
   HELLO, then ran it. The screen showed PERSISTENT DISK.
5. Inserted it with write protection and attempted SAVE "BLOCK",8.
6. Read the drive's status through BASIC: 26 WRITE PROTECT ON.
7. Verified the D64 checksum was unchanged by the protected run.
8. Exercised directory discovery through LOAD "$",8 followed by LIST.

The protected-write and directory scenarios were rerun after readability
cleanup, with zero observed audio underruns. Crash consistency, swapping
between distinct disks during a multi-disk game, and removal during writes
remain untested.

### Live screen and sound capture

`python3 scripts/test-capture.py` and its `--mute` variant both pass with
SDL dummy drivers. Each run exercised the real VICE core for about 31 s:

- Decoded RGB PNG data and checked every PNG chunk checksum.
- Parsed stereo, 48 kHz, signed 16-bit WAV data and found nonzero SID samples.
- Verified shorter startup windows and full three/five-second windows.
- Combined image/audio observations and audio-only requests both worked.
- Rejected malformed, oversized, unsupported, and invalid-window requests.
- Accepted a request split across multiple socket writes.
- Refused a second host's attempt to replace the first host's socket.
- Expired idle/slow-reading clients while frame sequences kept advancing.
- Survived an abruptly disconnected client without SIGPIPE shutdown.
- Interrupted an idle connection promptly on SIGTERM and removed the socket.
- Captured nonzero PCM with playback muted as well as unmuted.

A separate 33.01 s run used the actual window and audio device with live
capture enabled: 1,641 frames, 49.713 effective fps including startup,
19.950 ms median interval, 2.249 ms p95 loop work, zero observed audio-queue
underruns, and zero queue resets. The returned PNG was visually inspected;
a three-second WAV contained 144,000 stereo frames at 48 kHz.

The unmuted dummy-driver run counted 45 queue-underrun episodes; the actual
device run above counted none. Dummy-driver results are not a physical
playback-quality test. Captured PCM is generated core output, not a recording
from the speakers. No long-term drift or subjective quality claim is made.

See [the capture protocol](capture-protocol.md) for reproduction and limits.

### Live controls, reset, and disk collection

`python3 scripts/test-controls.py` passes against the pinned real core with
SDL dummy drivers and muted playback. It drives the public controller SDK,
not a debugger or direct emulator-memory API:

- Independent key-down/key-up and manual cancellation of ongoing typing.
- Both joystick ports: rendered BASIC reads showed 7/27 while held, then
  31/31 after their finite deadlines expired.
- A disconnected keyboard sender did not stop subsequent control requests.
- Repeated reset command IDs were deduplicated without a second reset.
- Reset interrupted a running BASIC loop, cleared input and old PCM, and
  changed the observation epoch.
- The disk remained inserted across reset; an ejected drive remained ejected.
  The latter showed FILE NOT FOUND when attempting to load the saved program.
- A recursively scanned source D64 was exposed by ID/label, not host path.
- A BASIC program was saved, then loaded and run in a new host process from
  the same persistent working copy. Rendered output showed LIVE DISK.
- A protected SAVE returned 26 WRITE PROTECT ON; working-copy checksums were
  unchanged. The supplied original's checksum was unchanged throughout.
- All hosts exited normally on SIGTERM and removed their socket paths.

The tests wait for bitmap-matched READY prompts rather than assuming a
finished typing sequence implies finished disk I/O. Native screenshots were
visually inspected for persistence, write protection, and joystick results.

Unit tests additionally exercise per-key renewal without obsolete releases,
input expiry while a receipt lock is held, queued/application failure states,
queue bounds, scenario takeover, collection locking, skipped source symlinks,
and persistence without overwriting an existing working copy.

See [live control semantics and SDK](live-controls.md) for reproduction,
reset caveats, receipt retention, and disk limits.

### Shutdown

A separate dummy-driver run received SIGTERM while running. It exited
normally and wrote its final observation and metrics. Window lifecycle and
signal handling stay outside native callbacks.

## Source checks

- `./scripts/zig build test`: 20 tests pass.
- `./scripts/check-style.sh`: passes Zig formatting and the 80-column check.
- `./scripts/zig build -Doptimize=ReleaseSafe`: succeeds.
- Independently building the pinned VICE core succeeds.

Unit coverage includes owned/padded frames and all three supported pixel
formats; observation queue validation and worker shutdown; physical key
mapping; input replacement; modifier timing; canceling pending typing;
independent joystick expiry; invalid script rejection; PCM ring wrapping,
owned audio windows and WAV encoding; PNG rows and chunk checksums; capture
window validation and mailbox ownership; and socket permissions, collisions,
and replacement-safe cleanup.

The code follows the project's readability rules: workflow comments, bounded
line lengths, logical spacing, and small helpers for dense dispatch paths.
Serialized JSON text payloads remain intact so cleanup does not alter the
programs used by the scenarios.

## Pi SDK resident

The resident is **stock Pi 1.7.0** plus a C64 extension. Pi supplies the
editor, task lifecycle, model/provider/thinking controls, session
picker/resume, compaction, and rendering. Its launcher starts or reuses a
persistent C64. A separate profile, explicit discovery restrictions, a
C64-only tool allowlist, and a final prompt projection isolate it from
coding Pi.

`npm test` passes 27 local tests, including actual SDK adapter HTTP 400/429
rejections with one request and privacy-filtered diagnostics. The account-
catalog lookup is bounded and tested without real credentials; Pi's static
OpenAI catalog is not treated as an entitlement list. Prompt/bookshelf
bounds, strict tool schemas, native typing batches, and isolation checks are
covered. See [the boundary audit](pi-sdk-boundary.md).

A stock-Pi interactive smoke (temporary scripted server/host, not committed)
passed task-to-task continuation in one conversation, `/new`, `/resume`,
interrupt, `/reload`, `--verbose`/thinking display, and isolation from
inherited API keys and parent project context. It verified every request
carried exactly the 13 C64 tools and no host/parent path.

Real-core scripted-inference acceptance covers manual lookup, BASIC
entry/save/reset/reload, protected originals, continuing frames during
inference, automatic host startup, and reconnect without reset. These tests
use temporary collections, not the operator's downloaded software shelf.

The operator completed sign-in, and live account model listing succeeded.
An attempted `gpt-4.1-mini` inference was rejected as unsupported. No
sustained real-provider resident operation is claimed yet; the operator has
received streamed model text.

## Known limits

- The current Pi resident receives screenshots, not audio input.
- Receipt history is bounded, not durable exactly-once command execution.
- Catalog scans occur at startup; initial support is D64 only.
- Reset cannot recover a core that stops returning from native calls.
- Only one core instance per process; no hot reload of VICE globals.
- Scripted images use PPM; live PNG uses stored DEFLATE, not compression.
- Only the latest image is retained; no recent-frame batch or media stream.
- Only a subset of keyboard behavior has been exercised end to end.
- No long-session audio drift correction or adaptive resampling.
- Timing samples are retained for the whole run; production sessions should
  use bounded statistics or incremental aggregation.
- CLI and scripts are trusted. The host is not an OS security sandbox.
- No game-specific automation or privileged memory/debugger interface.

All captures, disks, toolchains, dependency checkouts, and core binaries are
local ignored artifacts. No ROMs, games, or core binaries are committed.
