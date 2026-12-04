# Native-host verification

## Environment

- Linux x86-64 on this computer.
- Zig 0.15.2; executable built with ReleaseSafe.
- VICE libretro x64sc 3.10, independently built in this repository.
- VICE revision: `9dba3735d988a857a596cabcc0281ad20bcc90e4`.
- SDL header revision: `5d249570393f7a37e037abf22cd6012a4cc56a71`.
- Installed SDL2 runtime loaded dynamically.
- Core-reported timing: 50.124542 fps and 48,000 Hz stereo audio.

No Python runtime is needed to build or run the host. A copy of the old core
was used for the first boot test; it was then replaced with an independent
build from the pinned source using this repository's build script.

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

These are scheduling and queue measurements, not an independent recording of
physical audio quality. The results are comparable to the Python prototype;
no performance improvement is claimed from changing languages.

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

A new D64 was created locally, not copied from the Python project.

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

### Shutdown

A separate dummy-driver run received SIGTERM while running. It exited
normally and wrote its final observation and metrics. Window lifecycle and
signal handling stay outside native callbacks.

## Source checks

- `./scripts/zig build test`: 8 tests pass.
- `./scripts/check-style.sh`: passes Zig formatting and the 80-column check.
- `./scripts/zig build -Doptimize=ReleaseSafe`: succeeds.
- Independently building the pinned VICE core succeeds.

Unit coverage includes owned/padded frames and all three supported pixel
formats; observation queue validation and worker shutdown; physical key
mapping; input replacement; modifier timing; canceling pending typing;
independent joystick expiry; and invalid script rejection.

The code follows the project's readability rules: workflow comments, bounded
line lengths, logical spacing, and small helpers for dense dispatch paths.
Serialized JSON text payloads remain intact so cleanup does not alter the
programs used by the scenarios.

## Known limits

- No live IPC, agent process, or LLM integration yet.
- Only one core instance per process; no hot reload of VICE globals.
- PPM observations, not compressed images or an image-stream protocol.
- Only a subset of keyboard behavior has been exercised end to end.
- No long-session audio drift correction or adaptive resampling.
- Timing samples are retained for the whole run; production sessions should
  use bounded statistics or incremental aggregation.
- CLI and scripts are trusted. The host is not an OS security sandbox.
- No game-specific automation or privileged memory/debugger interface.

All captures, disks, toolchains, dependency checkouts, and core binaries are
local ignored artifacts. No ROMs, games, or core binaries are committed.
