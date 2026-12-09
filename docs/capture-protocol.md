# Screen and sound capture requests

These operations are read-only. The socket also supports
[live keyboard, joystick, disk, and reset controls](live-controls.md).

## Display-only commentary

When started with `--commentary`, the same socket accepts an
operator/extension-only `commentary` operation:

```json
{"version":1,"id":1,"op":"commentary","text":"I will try the other disk."}
```

It replaces a latest-value display mailbox with at most 8192 UTF-8 bytes
of Markdown. Optional `model` is a single-line UTF-8 model identifier of at
most 128 bytes; optional `reply` is an unsigned 64-bit reply identifier.
Successive snapshots of the same nonzero reply preserve page timing; a
new identifier restarts at page one. Omitted/zero identifiers restart on
each snapshot, for simple operator clients. Without a model, the heading
is `MODEL`. An empty text clears the card.

Malformed UTF-8 and C0/C1 controls other than newline are rejected. Model
labels cannot contain newline. Other parameters are rejected. Commentary
allows a 65536-byte encoded request including LF; all other operations
retain their 1024-byte limit. Success uses the standard response header
without media, acknowledging acceptance, not rendering. No command ID or
native-control receipt is involved.

The worker copies text into owned bounded storage. The emulation thread
takes it without waiting for a worker lock and draws it only in the SDL
overlay. It never writes to C64 memory, frame history, captured pixels,
or input state. Updates can supersede earlier unrendered values. Each
accepted snapshot refreshes the final hold, not the current reading page.
Pages advance from the beginning with six seconds per page; the final page
holds for six seconds after appearance or the last update, then fades over
three seconds. Clients must not send heartbeats or repeat unchanged deltas.

Without the startup flag, requests return `CommentaryDisabled`. Missing
text returns `MissingText`, excess text `CommentaryTooLong`, and invalid
text `InvalidCommentary`. Older hosts reject the unknown operation;
clients must report failure without automatic replay. This is not a
model-facing generic RPC or a thinking transport.

## Enable and use

Run the host from the repository root:

```bash
host_state="${XDG_STATE_HOME:-$HOME/.local/state}/c64-resident"
mkdir -p "$host_state"
./zig-out/bin/c64-host --socket "$host_state/host.sock" \
  --script examples/demo.json
```

In another process:

```bash
# Current screen only.
python3 scripts/capture.py --output captures/screen

# Current screen and up to two seconds of recently generated audio.
python3 scripts/capture.py --audio-ms 2000 --output captures/combined

# Up to three seconds of recent audio, without an image.
python3 scripts/capture.py --listen --output captures/sound
```

The optional client uses only the Python 3 standard library. The host and
its encoders remain native Zig and need no additional codec libraries.
The client writes `metadata.json`, plus `screen.png` and/or `audio.wav` when
present. Matching filenames are overwritten; unrelated or older files are
not removed. The host receives no output filenames or arbitrary file paths.

For an agent adapter, import `capture` from `scripts/capture.py` and call:

```python
metadata, png_bytes, wav_bytes = capture(socket_path, audio_ms=2000)
metadata, png_bytes, wav_bytes = capture(socket_path, listen=True)
```

Attach the returned image/audio bytes to the model's supported media input.
This standalone Python client has no model SDK integration. The resident's
TypeScript adapter supplies text/images to Pi; it does not attach WAV audio.

## Recent visual history

The host retains every delivered video frame for the last 10 seconds by
default. Set `--history-ms N` on the host or resident launcher to change
retention (1–30000 ms). Pixel storage is capped at 256 MiB using actual row
pitch; unusually large frames or higher rates can shorten retention.
The newest ring slot also serves as the latest framebuffer: history does
not add a second continuous pixel-copy pass.

Request a backward-looking interval and image count together:

```json
{"id":1,"op":"observe","history_ms":2000,"frames":10,"audio":true}
```

The emulation thread snapshots one interval ending at `snapshot_ns`.
It copies at most 16 selected frames into an owned job; the socket worker
encodes them without holding the mailbox lock. Selection uses the nearest
distinct retained frames to evenly spaced timestamp targets, oldest first,
including the newest available frame. A count of one selects the newest.
No interpolation or artificial duplicate frames is used.

History responses have `image: null`, an `images` metadata array, and a
`history` object. After the JSON header, PNG payloads appear in array order,
followed by optional WAV bytes. Each image has the same metadata fields
as a single screenshot. The aggregate media limit remains 32 MiB.

`history` reports `requested_ms`, `requested_frames`, `returned_frames`,
the requested `start_ns`/`end_ns`, the ring's
`retained_start_ns`/`retained_end_ns`, and `partial`. Startup, reset,
geometry changes, storage limits, or too few available frames can make a
request partial. It returns only available frames, never waits for future
frames, and never combines reset epochs. If no frame lies in the requested
interval it returns `NoVideoFrame`.

With `audio:true`, generated PCM is selected inside the same requested
interval. Its actual bounds are reported in `audio.start_ns` and
`audio.end_ns`; missing samples are not padded. Audio generation and video
delivery need not end on precisely the same nanosecond. PCM retention is
30 seconds. Legacy `audio_ms` requests remain supported up to 5000 ms, but
cannot be combined with history parameters.

The model-facing tool accepts:

```json
{"text":false,"history_ms":2000,"frames":10}
```

It returns labeled chronological images. Short windows with a high frame
count expose fast animation; longer windows show transitions. Text reads
remain immediate and reject history parameters. Audio remains available
to operator clients, not the current image-only model adapter.

From the command line:

```bash
python3 scripts/capture.py --history-ms 2000 --frames 10 --audio
```

Python `capture(..., history_ms=2000, frames=10, audio=True)` returns
`(metadata, list_of_png_bytes, wav_bytes)`; ordinary capture calls retain
their single-PNG return shape. The TypeScript controller exposes history
PNGs as `capture.images`; `capture.image` remains the single-image field.

## Experimental screen text

The standard local build uses the 4 KiB stock C64 character ROM in
`vendor/vice-libretro/vice/data/C64/chargen-901225-01.bin` when the host
starts from the repository root with a control socket. The ROM supplies
bitmap templates, not emulator memory; it is not embedded in the host or
committed to the repository.

If that file is unavailable, screenshots still work and the text request
returns `ScreenTextDisabled`. To supply a different local ROM file, start
the host with `--text-charset /path/to/chargen`.

`{"id":1,"op":"screen_text"}` returns JSON only. The `screen_text` object
contains `rows` (25 strings of 40 cells, with spaces retained), `encoding`,
`captured_ns`, and `sequence`. Text always includes
recognized stock-ROM Unicode symbols, with the fixed marker
`encoding:"unicode"`; there is no format flag or ASCII mode. Each row
contains 40 Unicode scalar values, not necessarily 40 bytes or UTF-16 code
units.
See [symbol mapping and compatibility](text-symbols.md). The usual response
`snapshot_ns` and `epoch` apply. From Python, use
`Controller(socket_path).screen_text()["screen_text"]`. Placeholder and
recognition-quality counters are not part of the response.

The worker matches 8×8 tiles from the default 384×272 bordered PAL frame
against both stock font banks. Pixels outside the text grid are ignored,
so border raster effects do not affect recognition. It finds the background
by pixel frequency, allows a different ink color per cell, and recognizes
reversed glyphs. A blinking block cursor reads as a space. Unmatched or ambiguous cells are
`~`. Recognized graphics use standard Unicode symbols where unambiguous.
There is no ceiling on unreadable cells: preserve any confidently readable
text and leave holes where recognition failed. The unmatched-cell count is an internal
diagnostic; no quality counters are sent to the model.

Blank screens, unsupported geometry, a failed background check, or
no confidently readable text still return an error. This is pixel
recognition, not a VIC-II mode check: sprites, custom fonts, split screens,
and bitmap graphics can obscure text or look like it. Request an image
when unreadable cells affect the task; incomplete text does not trigger an
automatic screenshot fallback.

## Request framing

Transport: local Unix-domain stream socket, explicitly enabled by
`--socket PATH`. One connection carries exactly one request and one response;
the server closes it afterward. Clients must reconnect for each observation.
The socket path's parent directory must already exist.

Send a UTF-8 JSON object terminated by LF. The complete request including LF
must fit within 1024 bytes, except display-only commentary (65536 bytes).
The framing buffer is bounded at 65536 bytes; other operations are checked
against their original limit after parsing. Fragments can arrive in
separate socket writes.
Unknown fields, duplicate fields, invalid types, and unknown operations are
rejected. Only the first line is processed; pipelining is not supported.

```json
{"version":1,"id":1,"op":"observe","audio_ms":2000}
```

- `version`: optional; defaults to 1. Only version 1 is supported.
- `id`: required unsigned 64-bit integer, echoed in the response.
- `op`: required. `observe` and `listen` return media; `screen_text` returns
  text only and accepts no additional parameters. See the live control
  document for other operations on this socket.
- `audio_ms`: optional integer or null. Omitted/null defaults to 0 for
  `observe` and 3000 for `listen`. Maximum 5000; `listen` requires at least 1.

`observe` returns the latest completed screen, optionally with recent sound.
`listen` returns sound only. Requests do not advance, pause, or otherwise
control the emulator. These are recent-window reads, not requests to wait
while recording a future interval. Reads do not consume the audio ring;
windows from consecutive requests can overlap.

## Response framing

Read exactly:

1. Four bytes: unsigned big-endian JSON header length.
2. That many UTF-8 JSON bytes, without a line terminator.
3. PNG bytes: `image.byte_length` for a single image, or each
   `images[i].byte_length` in array order for history.
4. `audio.byte_length` WAV bytes, if `audio` is non-null.
5. EOF.

Stream reads can be short. Do not treat a socket read as a message boundary.
The supplied client bounds headers to 256 KiB and combined payloads to 32 MiB.
Successful responses have these fields:

```json
{
  "version": 1,
  "id": 1,
  "ok": true,
  "clock": "host_monotonic_ns",
  "snapshot_ns": 31010000000,
  "epoch": 0,
  "image": {
    "mime_type": "image/png",
    "byte_length": 313704,
    "width": 384,
    "height": 272,
    "captured_ns": 31009000000,
    "sequence": 1540
  },
  "audio": {
    "mime_type": "audio/wav",
    "byte_length": 384044,
    "sample_rate": 48000,
    "channels": 2,
    "frames": 96000,
    "requested_ms": 2000,
    "start_ns": 29008000000,
    "end_ns": 31008000000,
    "duration_ns": 2000000000
  },
  "error": null
}
```

Lengths and timestamps above are illustrative, not constants. An absent
payload is null, not an empty image/audio object. PNG is RGB, 8 bits per
channel, at the core's native dimensions with no resizing or OCR. The
encoder currently uses stored DEFLATE blocks rather than compression, so
PNG payloads are approximately raw RGB size. WAV is signed 16-bit
little-endian stereo PCM at the core's reported sample rate.

## Clock and window semantics

All `*_ns` timestamps share the host's monotonic timer. Its zero point is
before SDL/core initialization, not Unix time, C64 cycles, or loop start.
The clock resets on a new host process; do not compare different launches.

- `snapshot_ns`: time the emulation thread serviced the capture request.
- `image.captured_ns`: time the latest non-null video callback was copied.
- `epoch`: reset generation; increments after a live reset, without resetting
  the host clock. Pre-reset and post-reset sequences must not be conflated.
- `image.sequence`: increasing count of delivered non-null video updates
  within the host process; reset clears history but does not restart this
  counter. Null duplicate-frame callbacks retain the previous pixels and
  their sequence/timestamp.
- `audio.end_ns`: arrival time of the latest nonempty PCM callback.
- `audio.duration_ns`: exact sample duration, rounded down to nanoseconds.
- `audio.start_ns`: estimated start, `end_ns - duration_ns`, clamped to zero.

Image and PCM are copied together after a completed core frame. They share
a clock, but these are production timestamps, not display scanout or physical
speaker times. Audio start is inferred from sample count, not a timestamp
on every sample; host stalls can introduce gaps in wall time that this
continuous emulator-sample window does not describe. SDL queue latency does
not affect the captured PCM.

The PCM ring retains 30 seconds at the current sample rate. A request returns
the available suffix, which can be shorter during startup or after a rate
change. Check `frames` and `duration_ns`, not just `requested_ms`. A rate
change clears the ring rather than mixing sample rates. If no samples exist,
return `NoAudioSamples`. Muting playback does not mute capture.

## Errors and bounds

Failures return the same length-prefixed JSON header, `ok: false`, a short
`error` string, and null payloads. A valid parsed request retains its ID;
malformed JSON or an unreadable request uses `id: null`.

Examples: `InvalidRequest`, `UnsupportedVersion`, `InvalidAudioWindow`,
`RequestTooLarge`, `NoVideoFrame`, `NoAudioSamples`, `FrameTooLarge`.
Clients must also handle EOF/timeouts without a header: disconnected clients,
expired requests, and host shutdown do not guarantee an error response.

One capture worker serves one active connection at a time, with a kernel
listen backlog of four. Each accepted connection has a two-second total
I/O/capture deadline, not a deadline extended by every received byte. An idle
or slow-reading client can delay another capture, but never emulation.
Bounded encoding work is not preempted by this deadline. Socket waits use
20 ms poll timeouts so shutdown can interrupt them promptly.

The mailbox holds at most one pending request or owned capture. The main
thread uses a nonwaiting mutex attempt; a busy mailbox is serviced on the
next frame. It only copies bounded pixels/PCM, never encodes media or waits
on socket I/O. Captures over 16 MiB of source pixels or 4,194,304 pixels
are rejected. Audio rates are limited to integer rates from 8 to 192 kHz.

## Local access and lifecycle

The socket is created with mode 0600 before listening. The host refuses to
overwrite an existing socket, regular file, or symlink. After a crash, inspect
and remove a stale socket yourself only after confirming its owner stopped.
On orderly shutdown the host removes its socket only if the pathname still
has the inode it created. Use a private parent directory if other local users
are untrusted; socket permissions are not a full OS sandbox.

Media requests expose rendered pixels and generated sound, not machine
memory, registers, disk file listings, or arbitrary paths. Input, disk
selection, and reset use the [live control operations](live-controls.md).
After reset, media can briefly be unavailable while stale frames are
suppressed and the core starts producing fresh output.

## Checks

See [verification](results.md) for commands, dependencies, and capture/text
test coverage. Capture integration checks retain artifacts under ignored
OS temporary `c64-capture-*` directories. SDL dummy drivers do not test physical
speaker or display quality.
