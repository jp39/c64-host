# Host architecture

## Ownership boundary

The host is the persistent computer. An agent is a replaceable controller.
The host must keep running if a controller pauses, disconnects, or crashes.

A separate client can observe pixels/sound and control keyboard, joysticks,
disks, and reset through a Unix socket. A bounded command queue separates
network acceptance from native application. Native calls stay on the
emulation thread regardless of controller language. Standalone Python
capture/control clients are provided for operator scripts and tests.

The AI resident is a separate application and repository. It owns model
providers, authentication, sessions, prompts, books, scenario disks, and
model-facing tool policy. This host has no Pi or Hermes dependency.

## Threads inside the host

### Emulation / main thread

Owns the VICE instance, its dynamically loaded API, SDL window, controller
state, disk callbacks, and pacing clock.

At each iteration:

1. Process window-close events.
2. Apply due input changes and at most one queued live command. Input
   deadlines run even if a client is briefly reading status under a lock.
3. Run one core frame.
4. Present the latest video and submit generated audio.
5. Service a pending capture with bounded pixel/PCM copies, without waiting
   for a worker lock.
6. Sleep until the next deadline.

All libretro calls, including disk operations, remain serialized here.
Callbacks report errors through stored failure state so cleanup happens
after returning from C.

Video callbacks copy borrowed core pixels directly into a main-thread-owned
history ring. The latest frame is a borrowed view of the newest ring slot;
Core must not free that view separately. Retention defaults to ten seconds,
with a 256 MiB pixel cap based on actual row pitch. Reset invalidates slots
without reallocating storage. Workers receive owned copies of selected
frames, never views into reusable slots. No second continuous history copy
or per-frame pixel allocation is needed at stable geometry.

### Observation worker

Receives owned copies of frames and filenames through a small bounded queue.
It writes PPM files without holding the queue lock during disk I/O. It never
uses borrowed VICE buffers or calls into the core. Submission never waits
for its lock: contention reports `ObservationBusy`, and a full queue reports
`ObservationQueueFull`, without silently retrying or dropping a snapshot.

Shutdown drains queued jobs. The active emulation loop never joins a job.
This worker is not a general task executor or a place to run model SDKs.

### Socket worker

Owns the optional Unix socket, request parsing, PNG/WAV encoding, and
response delivery. It processes one connection at a time, with bounded
requests, media, and socket waits. It puts a request in a one-slot mailbox;
the emulation thread copies current pixels and recent PCM after a core frame.
A busy mailbox is skipped until the next frame, never waited on.

Copies are owned by the worker before encoding starts. Slow or disconnected
clients cannot hold a core buffer, delay input release, or grow an unbounded
frame queue. They can delay another capture until their deadline expires.
Shutdown interrupts socket polling and cancels pending captures.

Controls use a separate fixed-size FIFO and receipt history. The worker
validates and owns command data before enqueueing, then returns acceptance
without waiting for a frame. Only the main thread applies commands. Request
IDs correlate responses; command IDs provide bounded deduplication and
application status. Initial catalog scanning happens before emulation,
not on insertion requests. A collection lock outlives the core. Images
mount directly; only storage/ is writable and software is forced read-only.

See [live control semantics](live-controls.md) and
[the capture protocol](capture-protocol.md) for exact framing and limits.

## Input rules

- Live key-down/key-up is independent per key; renewed presses replace only
  that key's expiry deadline. Holds expire locally without client activity.
- Manual keys cancel automated typing, not unrelated manually held keys.
- Joystick replacement and expiry are independent for each physical port.
- Typing is a bounded physical state machine, never a clipboard injection.
- Operator scripts use lane generations to invalidate obsolete releases.
  Scripted typing queues only its next scan transition; a stall stretches
  typing instead of applying an overdue press and release in one frame.
- First live physical mutation cancels pending script input/disk changes,
  retaining
  operator snapshots and quit. Avoid competing input sources in agent runs.
- Typing gives Shift its own scan before the character key.
- Physical C64 port numbers are translated to the configured libretro ports.
- The model will not receive a generic debugger or arbitrary-path API.

The script format and CLI paths are trusted operator configuration. Live
commands select direct catalog images by ID and cannot introduce host
paths. Native policy prevents software writes even if a client requests
a writable mount; storage images retain their changes across sessions.
These boundaries are not a substitute for OS-level isolation of the core.

Reset clears timed input, typing, SDL audio, recent PCM, and cached pixels.
It preserves the disk/eject intent and starts a new capture epoch. The
pinned VICE core defers reset; two frames of output are suppressed so stale
media cannot escape. Reset is not a host-process restart or disk rollback.

## Observation and time semantics

The core's video callback supplies pixels directly. A null callback buffer
means repeat the previous image. Copies retain row pitch, format, dimensions,
a monotonic capture timestamp, and a sequence number.

Audio callbacks copy signed 16-bit stereo PCM into a 30-second ring before
playback. Only the emulation thread touches the ring; capture requests take
owned chronological suffixes. Muting SDL output does not mute capture.
Changing sample rate clears the ring rather than mixing time bases.

Live image/audio responses include timestamps relative to the same host
timer, not Unix time. An audio window's end is the latest callback arrival;
its start is estimated from sample duration. These production timestamps do
not measure physical playback latency or describe wall-clock gaps exactly.
Early windows can be shorter than requested. See the protocol's clock rules.

Scripted image output remains PPM. Live responses use standard PNG and WAV;
encoding happens on the capture worker without external codec dependencies.
Metrics record the last frame timestamp and loop-start timer offset.
Timing percentiles use the last 4096 samples per series, with the scope,
limit, and actual sample counts recorded in `metrics.json`. Timing maxima
and frame counters cover the whole session; sample storage never grows.

The C64 runs at normal speed while no actions arrive. We do not pause for
model inference, emulate faster to hide latency, or queue indefinite holds.

## Remaining engineering work

- Measure long-session clock drift; add adaptive audio resampling only if
  measurements justify it.
- Explore persistent machine snapshots and operator-only recovery controls.
- Harden filesystem access and process isolation for unattended operation.
- Add stream capture; opt-in public reply commentary already renders as a
  fading host overlay without exposing private reasoning.

See [verification](results.md) for tested behavior and current limitations.

## Deliberate non-goals

No general RetroArch replacement, model SDK inside the host, remote host HTTP
service, shared-memory video transport, live stream encoder, or game-specific
reactive helper bot.
Keep VICE as the engine and keep the frontend small.
