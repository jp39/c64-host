# Verification and known limits

## Reproduce the checks

Run from the repository root after `./scripts/bootstrap.sh` and `npm ci`:

```bash
./scripts/check-style.sh
./scripts/zig build test --summary all
./scripts/zig build -Doptimize=ReleaseSafe
npm run check
npm test
```

Real-core checks additionally need the full `./scripts/build.sh` build.
Disk tests need `c1541` from standalone VICE on PATH:

```bash
python3 scripts/test-capture.py
python3 scripts/test-capture.py --mute
python3 scripts/test-controls.py
python3 scripts/test-screen-text.py
npm run test:host
```

These checks create disposable hosts and fresh disks/state, not connections
or writes to the operator's running C64. Node tests use scripted loopback
inference, never paid inference or real account credentials. Runtime output
is ignored by Git; integration checks retain artifacts in OS temporary
directories. Host logs and auxiliary state use the
[XDG storage layout](storage-layout.md).

## Automated coverage

### Native unit tests

`./scripts/zig build test` covers:

- Owned/padded pixels, RGB conversion, PNG checksums, and PPM worker output.
- History wrapping, distinct timestamp selection, reset invalidation without
  reallocation, and sequence continuity across clearing.
- PCM wrapping, aligned audio windows, and WAV encoding.
- Physical key mapping, modifier timing, typing cancellation, independent
  key renewal/expiry, joystick expiry, and invalid scenario input.
- Live command bounds, receipts, deduplication, and scenario takeover.
- Direct disk persistence, forced software protection, symlink/hard-link
  rejection, and collection locking.
- Capture mailbox ownership, audio-only reads, socket permissions,
  collisions, and replacement-safe cleanup.

### Resident tests

`npm test` covers prompt replacement, bookshelf bounds/symlink rejection,
strict tool arguments, sequential native typing batches, cancellation and
uncertainty without replay, Unix framing/media validation, preview output,
and native-launch readiness/reuse using a disposable mock executable.
Startup selects available JiffyDOS or stock, honors explicit stock, and
attaches without changing a different or unknown running firmware.

Stock-Pi subprocess tests check the actual launcher/extension/provider path:
HTTP 400/429 errors make one request, preserve useful diagnostics, and omit
private response fields. Successful requests contain exactly the character
prompt and fixed C64 declarations, without inherited context, secrets, or
host paths. They also check whole-batch rejection and recovery at the
32-call limit, fatal reused IDs/non-C64 calls/uncertain input, attach-only
startup failures before inference, and host-free help. These tests do not
need VICE.

### Real-core checks

- `test-capture.py`: decodes PNG/WAV, checks recent audio and multi-image
  history, rejects invalid windows/frames, and exercises fragmented requests,
  slow/disconnected clients, socket collisions, and prompt shutdown. Muting
  playback does not mute captured PCM.
- `test-controls.py`: checks rendered joystick values, independent keyboard
  controls, reset/deduplication/epochs, preserved disk/eject intent, BASIC
  direct save/reload across hosts, optional storage write protection, and
  forced software protection even with readonly:false and after reset.
- `test-screen-text.py`: checks BASIC listings, disk directories, both stock
  font banks, Unicode symbols including a supplementary-plane fragment,
  partial text with 40 unmatched multicolor cells, blank-screen rejection,
  and screenshot availability afterward.
- `npm run test:host`: runs BASIC entry/save/reset/reload and manual lookup
  through Pi's real Chat Completions adapter. It checks continued frames
  during inference, persistent direct storage, launcher startup before
  inference, model-controlled power, and reuse without reset after resident
  exit. With licensed ROMs installed it also
  checks JiffyDOS selection, no-op reuse, and rejection of profile changes
  while running.

Interactive session navigation, reload, thinking display, and interruption
were also checked manually. They are not all covered by committed tests.
These checks validate local protocol behavior, not provider-account access.

Optional licensed-firmware verification:
`python3 scripts/test-jiffydos.py` checks boot banners, paired drive loading,
reset/save/reload, persistent direct disks, and load acceleration using fresh
hosts/disks. See [JiffyDOS setup](jiffydos.md) for asset provisioning.

## Recorded timing observations

Environment: Linux x86-64, Zig 0.15.2 ReleaseSafe, pinned VICE x64sc and SDL
headers from [the dependency notices](../THIRD_PARTY_NOTICES.md), installed
SDL2 runtime. The core reported 50.124542 fps and 48 kHz stereo.

An earlier 43-second `examples/demo.json` run with a real window/audio device
recorded 2,142 core frames, 19.950 ms median frame interval, 19.972 ms p95
interval, 2.753 ms p95 loop work, a roughly 291 ms startup delay, and zero
observed queue-underrun episodes. A separate 33-second live-capture run
recorded 2.249 ms p95 loop work and zero underruns on that device.

A short history comparison measured p95 loop work around 2.3 ms with either
1 ms or 10 s retention. Ten-second history used roughly 244 MiB total host
RSS; retention is capped at 256 MiB of pixels, not total process memory.
Some dummy-audio runs recorded underruns; neither those nor the short
real-device runs establish physical audio quality or stall-free operation.
These are historical observations, not current benchmark guarantees.

## Known limits

- Pixel text recognition supports stock ROM glyphs at default PAL geometry,
  not general OCR. Custom fonts and graphics require image observation.
- The resident receives text/images, not native captured WAV audio.
- History is bounded by time, geometry, and memory; it is not a recording or
  a live media stream. Reset and startup can return partial windows.
- Receipt history is bounded, not durable exactly-once execution.
- Disk catalogs are startup-only and D64-only. Crash consistency and disk
  removal during writes are not established by save/reload tests.
- Reset cannot recover a core hung inside a native call. There is one core
  instance per process and no VICE hot reload.
- Scripted images use PPM; socket PNG uses stored DEFLATE, not compression.
- Long-session clock drift and adaptive resampling remain unaddressed.
  Timing samples currently grow for the whole run.
- CLI paths and software are trusted operator inputs, not an OS sandbox.
- No game-specific automation or privileged memory/debugger interface.
