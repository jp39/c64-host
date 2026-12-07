# Optional internet modem

The host can present a Hayes-compatible modem through VICE's emulated
C64 user port. Internet TCP connections are made by a separate, host-owned
[tcpser](https://github.com/go4retro/tcpser) process. No physical modem,
telephone line, or C64 TCP/IP stack is required.

## Build and start

From the repository root:

```bash
./scripts/build.sh
./zig-out/bin/c64-host --modem
```

Or let the resident launch the configured machine:

```bash
./scripts/c64-pi --modem
```

The option is startup-only and off by default. It is retained in the
resident's resume command and configured power-on options. Attaching to an
existing host never changes its modem configuration or starts another
modem. The host and modem survive the resident exiting; powering off the
host stops its modem too.

The host resolves `.tools/tcpser/tcpser` relative to its installed location
under `zig-out/bin/`, not through PATH. It never fetches or builds at runtime.
For an existing checkout, rebuild individual components with
`./scripts/build-tcpser.sh`, `./scripts/build-core.sh`, and
`./scripts/zig build -Doptimize=ReleaseSafe` as appropriate. The core build
applies the tracked modem patch and records patch/adapter hashes locally.
Missing tcpser, a failed startup exchange, or an incompatible core is an
explicit startup error, not a silent fallback to an offline machine.

## C64 terminal settings

Boot CCGMS Future or Novaterm from the protected software collection. Choose:

- Serial interface/driver: **User Port** (ordinary Commodore wiring).
- Baud rate: **1200**.
- Eight data bits, no parity, one stop bit (8N1), if configurable.
- Full duplex/local echo off. The host initializes modem echo off.
- PETSCII for a Commodore BBS, or ASCII for a service that expects it.

Do not select SwiftLink, Turbo232, or UP9600 for this initial implementation.
Test with `AT` followed by Return; the modem should respond `OK`. Dial an
operator-selected destination with, for example:

```text
ATDTbbs.example.org:6400
```

That hostname is an example, not a provisioned service. The remote service
must accept raw TCP or compatible Telnet connections; tcpser is not an SSH
or HTTPS client. Use a separate writable storage disk for downloads or
saved settings. Software images remain protected.

## Transport, safety, and failures

VICE and tcpser exchange IP232 data over a private Unix socket pair. There
is no IP232 TCP listener to expose or race over. Socket-backed stdin/stdout
are intentional: upstream's stdio mode reads with `recv()`, not `read()`.
The host checks readiness with a bounded AT exchange before booting VICE.

The pinned tcpser always creates a separate incoming-call listener. The
host binds it to **127.0.0.1 with an OS-assigned port**, never a public
interface. Incoming internet calls and a configurable listening port are
not provided. Other local processes are not isolated by a loopback bind.
Outbound calls can reach internet or LAN destinations accessible to the
host: this is not a network sandbox or destination allowlist.

The child receives no inherited environment or host file descriptors
beyond its private transport and null stderr. Terminal traffic is not
traced or copied to host logs. This does not encrypt remote connections:
avoid sending sensitive passwords over plain TCP/Telnet services.

All core calls remain on the emulation thread. The adapter does bounded,
nonblocking reads and writes; no DNS lookup, connect, blocking I/O, or
worker lock can stall a live frame. A full outbound queue, short write,
closed transport, or exited child disables the modem and emits one host
error. A still-running failed child is signalled without waiting in a frame.
The C64 continues offline. There is no automatic process restart,
command retry, or redial. Reset resets the emulated serial interface and
can hang up the call; it does not spawn another modem.

Normal host shutdown gives the owned child a bounded termination grace,
then kills/reaps it if needed. Linux parent-death handling also kills it
if the host exits abruptly. A manual native host logs errors to its
terminal; a resident-started host writes them to its reported host log.

## Validation

After building, run:

```bash
python3 scripts/test-modem.py
```

This checks split IP232 frames, literal escapes, bounded backpressure,
loopback dialling through the real C64 serial hardware, reset, default-off
behavior, missing binaries, child failure, and shutdown. Tests use a local
fake BBS and disposable system, output, software, and storage directories;
they never call a public service or modify saved disks.
