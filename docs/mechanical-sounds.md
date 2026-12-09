# Mechanical room sounds

The host can mix recorded keyboard, joystick, and power-switch impacts with
C64 audio. These are room sounds, not a change to the SID or to the C64's
keyboard behavior. No VICE sources or emulated memory are patched.

## Provisioning

Install Python 3 and standalone `ffmpeg`, then run from the repository root:

```bash
python3 scripts/fetch-mechanical-sounds.py
```

This downloads checksum-pinned public previews, extracts short transients,
and provisions three mono PCM16 banks under ignored `assets/sounds/`.
Run `./scripts/zig build -Doptimize=ReleaseSafe` afterward to install banks
and notices under `zig-out/share/c64-host/sounds/`. Runtime lookup follows
the host executable, not the current directory; `--sound-dir` overrides it.
Each bank has attribution and provenance sidecars. The script skips complete
existing installations and refuses partial installations or overwrites.
The recordings are not committed or covered by the project's MIT license.

New keyboard banks include the two audition-approved ordinary-key pairs
near 7.63/7.70 and 8.13/8.22 seconds. Existing banks still load unchanged;
rerunning provisioning does not replace them. To audition a refreshed bank
without replacing installed files, build into a fresh directory:

```bash
bank_dir=$(mktemp -d)
python3 scripts/fetch-mechanical-sounds.py "$bank_dir"
python3 scripts/test-mechanical-sounds.py "$bank_dir/keyboard.wav"
```

This provisions the same three licensed sources, not new recordings. The
last command starts only disposable hosts and retains their audition WAVs.

Start a new host normally to hear them. Provisioning or rebuilding does not
alter a running host: save first and choose when to power-cycle it. Missing
default banks produce one startup warning and leave those layers silent.
Malformed banks fail startup rather than being decoded as another format.
There are no downloads or decoders in the native host.

## Behavior

- Keyboard: press and release impacts follow actual changed keys, including
  modifiers. Space uses its own recorded press/release pair, identified
  by operator audition near 26 seconds in the source. Other keys select
  among the remaining three pairs without consecutive identical takes.
  Small pitch/level variations, subtle keyboard-position panning, and
  lower/heavier treatment of spacebar and Return reduce repetition.
- Joystick: each changed directional contact or fire button makes an impact
  on engagement and release. A diagonal can engage two switches; reversing
  direction releases one and engages another. Both joystick ports work.
- Holds and autorepeat: keeping a contact down or renewing an unchanged
  deadline does not make another sound. C64 software autorepeat is not a
  physical key movement.
- Resident text entry: modifier setup/release guards remain 40 ms. Key
  dwell favors 60 ms, sometimes 80 or 100 ms; released-key gaps favor
  20 ms, sometimes 40 ms, with brief 80 ms pauses at some spaces and
  80–120 ms at line boundaries. Frame scheduling quantizes these targets;
  stalls stretch typing rather than replaying scans. Text is unchanged,
  and sounds follow the resulting real edges, not a separate sound timer.
  Operator action scripts retain their fixed cadence.
- Power: a rocker impact accompanies new-host startup and graceful shutdown.
  Attaching, redundant power commands, and reset do not click the rocker.
  Shutdown discards queued SID audio and plays a short switch-only tail.
  This is bounded to 250 ms of draining, after emulation and capture stop.
  Forced kills, crashes, or unavailable audio hardware cannot play that tail.

Keyboard, joystick, and power-on impacts enter the same stereo PCM copies
used by speakers and WAV capture. `--mute` silences speakers, not captures.
The power-off tail is local playback only: the machine and capture service
are already stopped, so no fictitious future core audio is put in history.
The resident still does not receive native WAV files through its model tool.

An edge starts a voice in the next generated PCM buffer. Physical playback
is later: SDL primes an 80 ms queue and requests 1024-sample device buffers,
with additional device/backend latency possible. Capture timestamps describe
sample windows, not the instant sound reaches a speaker. A consistent delay
is not drift; underrun and queue-reset metrics help diagnose discontinuities.
No independent impact-onset jitter compensates for that playback delay.

Use these operator flags with the native host (a resident may forward them):

- `--no-keyboard-sound`
- `--no-joystick-sound`
- `--no-power-sound`
- `--mute` to mute all speaker output, including the SID

Like firmware and history settings, these configure new hosts only; attaching
does not reconfigure a live machine. The native host also accepts
`--keyboard-sound WAV` for an operator-supplied bank in the documented format.
No model tool can select files or reconfigure sounds.

## Recording credits and limits

- Keyboard: ["Commodore 64 keyboard sound" by ooguz][keyboard], a real C64C
  keyboard recording, licensed [CC BY 4.0][by].
- Joystick: ["Button click microswitch" by michaelkoehler][joystick], licensed
  [CC BY 4.0][by]. This is a representative recorded microswitch, not an
  authentic recording of a particular Commodore joystick.
- Power: ["Light Switch (on / off)" by Breviceps][power], [CC0 1.0][cc0]. This
  represents a physical rocker; it is not the C64's own switch recording.

Edits isolate, high/low-pass filter, level-adjust, fade, and assemble impacts.
Playback varies pitch and gain. The spacebar identification is based on
operator audition, not the creator's annotations: press at 25.9191 seconds,
release at 26.0129 seconds. Ordinary-key pairs 1 and 2 were also approved by
operator audition; their precise press/release pairing is inferred, not
creator-annotated. Pair 3 retains the previous 45.7061/45.7800-second take.
The hard Return near 8.63 seconds is not included. Other individual keys
are not identified; large-key pitch/level treatment remains an acoustic
approximation. Creators do not endorse the project. Preserve the credits,
source and license links, and
modification notice with redistributed banks. Credit the CC BY recordings in
published captures and stream descriptions when their sounds are included.
See also [third-party notices](../THIRD_PARTY_NOTICES.md).

[keyboard]: https://freesound.org/people/ooguz/sounds/517432/
[joystick]: https://freesound.org/people/michaelkoehler/sounds/219015/
[power]: https://freesound.org/people/Breviceps/sounds/457037/
[by]: https://creativecommons.org/licenses/by/4.0/
[cc0]: https://creativecommons.org/publicdomain/zero/1.0/

## Implementation and targeted validation

`src/mechanical_sound.zig` loads bounded regular, nonsymlink WAV banks on
startup. Each must be a canonical 44-byte WAV header followed by eight takes
of 2048 mono signed PCM16 frames at 44100 Hz: four activation takes, then four
release takes. For keyboard banks, the first activation/release pair
(indices 0 and 4) is reserved for Space; pairs 1–3 serve all other keys.
This layout also applies to operator-supplied keyboard banks. Joystick and
power banks still select among all four pairs. Runtime resampling is linear
and allocation-free.

Keyboard provisioning filters in float and normalizes before PCM16 export
so filter overshoot cannot clip the new takes. Explicit start offsets keep
the auditioned leading attacks: 7.612/7.687 and 8.115/8.217 seconds. Each
half remains a separate sample; source dwell is not a playback schedule.
Joystick and power provisioning retain their PCM16 extraction path.

All transitions and mixing remain on the emulation thread. Each layer has
32 fixed overlapping voices, replacing the oldest tail if exhausted. The
core's audio buffers are never edited; owned scratch PCM is mixed, saturated
rather than wrapped, then copied to the existing ring and SDL queue. Workers
receive only the existing owned capture copies. Silent layers preserve SID
samples exactly. Sample-rate changes/reset clear active tails, not counters.
`metrics.json` includes per-layer `mechanical_sound_events` counts.

Targeted checks, with provisioned core/SDL assets:

```bash
python3 scripts/test-fetch-mechanical-sounds.py
./scripts/zig test src/mechanical_sound.zig
./scripts/zig build -Doptimize=ReleaseSafe
python3 scripts/test-mechanical-sounds.py
```

The integration test uses disposable roots and dummy SDL, never the running
user machine or saved disks. It checks impact PCM, unchanged-contact quiet,
muted capture, real-core repeated/shifted/multiline typing, reset, disabled
layers, event counts, and graceful power-off playback draining. WAV excerpts
are retained under the printed temporary path for audition. Automated checks
do not certify subjective sound quality.
