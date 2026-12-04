# Host architecture

## Ownership boundary

The host is the persistent computer. An agent is a replaceable controller.
The host must keep running if a controller pauses, disconnects, or crashes.

The current implementation uses an in-process scenario adapter to validate
behavior. It is not yet a two-process agent system. The next milestone adds
a local Unix-socket transport without moving native calls off the emulation
thread.

## Threads inside the host

### Emulation / main thread

Owns the VICE instance, its dynamically loaded API, SDL window, controller
state, disk callbacks, and pacing clock.

At each iteration:

1. Process window-close events.
2. Apply due input changes.
3. Run one core frame.
4. Present the latest video and submit generated audio.
5. Sleep until the next deadline.

All libretro calls, including disk operations, remain serialized here.
Callbacks report errors through stored failure state so cleanup happens
after returning from C.

### Observation worker

Receives owned copies of frames and filenames through a small bounded queue.
It writes PPM files without holding the queue lock during disk I/O. It never
uses borrowed VICE buffers or calls into the core.

Shutdown drains queued jobs. The active emulation loop never joins a job.
This worker is not a general task executor or a place to run model SDKs.

### Future transport handler

Will accept bounded commands, enqueue them for the emulation thread, and
deliver responses without blocking that thread. Slow clients must not retain
unbounded frame copies or hold up input release.

This handler is not implemented yet.

## Input rules

- Actions have finite durations and release locally, independent of clients.
- New actions replace pending actions on the same lane.
- Each lane has a generation counter; obsolete releases become no-ops.
- Keyboard and the two controller lanes remain independent.
- Typing gives Shift its own scan before the character key.
- Physical C64 port numbers are translated to the configured libretro ports.
- The model will not receive a generic debugger or arbitrary-path API.

The current script format is trusted operator configuration. Catalog IDs
restrict scenario actions, but they are not a substitute for OS-level
filesystem isolation of the core.

## Observation and time semantics

The core's video callback supplies pixels directly. A null callback buffer
means repeat the previous image. Copies retain row pitch, format, dimensions,
and a monotonic capture timestamp.

Current image output is PPM; metrics also record the last frame timestamp
and the loop's starting offset in the host timer's coordinate system.
These timestamps are relative to the host timer, not Unix time. A live
protocol must return per-observation timestamps and make its clock basis
explicit. That protocol is still to be designed.

The C64 runs at normal speed while no actions arrive. We do not pause for
model inference, emulate faster to hide latency, or queue indefinite holds.

## Proposed next milestones

1. Add a Unix-domain socket with bounded framing, request IDs, acknowledgments,
   per-observation timestamps, and explicit error responses.
2. Exercise it with a separate scripted controller that sleeps and disconnects
   deliberately. Verify that controls release and audiovisual output continues.
3. Add a Python model client using the same controller surface.
4. Validate remaining C64 special keys, diagonals, and legal game software.
5. Test long-session clock drift, bound timing-statistics memory, and add
   adaptive audio resampling if measurements justify it.
6. Add persistent machine snapshots and operator-only recovery controls.
7. Harden filesystem access and process isolation before autonomous operation.
8. Add stream capture and public commentary without exposing private reasoning.

## Deliberate non-goals for the first milestone

No general RetroArch replacement, model SDK, remote HTTP service, shared-memory
video transport, live stream encoder, or game-specific reactive helper bot.
Keep VICE as the engine and keep the frontend small.
