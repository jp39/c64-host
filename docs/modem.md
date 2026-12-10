# Optional internet modem

The host presents an outbound Hayes-compatible modem through VICE's
emulated C64 user port. The modem is implemented in the host under MIT;
there is no tcpser dependency, helper process, physical modem, telephone
line, or C64 TCP/IP stack.

## Build and start

From the repository root:

```bash
./scripts/build.sh
./zig-out/bin/c64-host --modem
```

A separate resident can request this startup option through its launcher.
The option is startup-only and off by default. Attaching to an existing
host never changes its modem configuration. The host and modem survive
the resident exiting; powering off the host stops its modem too.

For an existing checkout, rebuild the host with
`./scripts/zig build -Doptimize=ReleaseSafe`. The VICE modem adapter is
unchanged; an older core without that adapter needs
`./scripts/build-core.sh`. An incompatible core is an explicit startup
error, not a silent fallback to an offline machine. Old installed tcpser
files are unused and are not needed when relocating the installation.

## C64 terminal settings

Use CCGMS Future or Novaterm with:

- Serial interface/driver: **User Port** (ordinary Commodore wiring).
- Baud rate: **1200**.
- Eight data bits, no parity, one stop bit (8N1), if configurable.
- Full duplex/local echo off. The modem defaults to echo off.
- PETSCII for a Commodore BBS, or ASCII for a service that expects it.

Do not select SwiftLink, Turbo232, or UP9600. Test with `AT` followed by
Return; the modem should respond `OK`. Dial an operator-selected
destination with, for example:

```text
ATDTbbs.example.org:6400
```

That hostname is an example, not a provisioned service. The remote service
must accept TCP or compatible binary-oriented Telnet, not SSH or HTTPS.
Use a writable storage disk for downloads or saved settings. Software
images remain protected.

## Supported modem subset

This is not a complete Hayes modem or a drop-in replacement for every
tcpser feature. Unsupported commands return `ERROR`, not fake success.

| Command | Behavior |
| --- | --- |
| `AT` | `OK` |
| `D[T/P]host[:port]` | Outbound dial; default port 23 |
| `D[T/P][IPv6]:port` | Bracketed IPv6 destination |
| `H[0]` | Hang up |
| `O[0]` | Return from online command mode to data |
| `Z[0]`, `&F[0]` | Hang up and restore defaults |
| `E0/1`, `Q0/1`, `V0/1` | Echo, quiet, verbose/numeric results |
| `I[0]` | Identify the host modem |
| `X0..4` | Accepted; no telephone dial-tone/busy detection |
| `&C1` | Carrier follows the connection |
| `&D0`, `&D2` | Ignore DTR drop, or hang up (default) |
| `&K0` | No modem hardware flow-control mode |
| `S0=0`, `S0?` | No auto-answer; no incoming calls |
| `S2=n`, `S2?` | Escape character; 43 default, >=128 disables |
| `S7=n`, `S7?` | Dial deadline, 1..255 seconds; 30 default |
| `S12=n`, `S12?` | Escape guard time, 0..255 x 20 ms; 50 default |
| `+NET=0/1` | Raw TCP / Telnet (default); set before dialing |
| `A` | `NO CARRIER`; incoming calls are not supported |

Commands can be combined after `AT`, for example
`ATQ0V1X4&C1&D2&K0S0=0`. End commands with Return. Backspace edits a
command; overlong commands return `ERROR`. Any serial data during a
pending dial aborts it. There is no phone book, saved modem profile,
automatic redial, or incoming-call listener.

In data mode, `+++` enters command mode only after the configured silence
before the first plus and after the third plus. Unsuccessful escape
sequences are transmitted as data. `ATO` resumes the existing connection;
`ATH` hangs up. Remote disconnect and failed dialing return `NO CARRIER`.
Verbose connections report `CONNECT 1200`; numeric mode uses result 5.

Telnet mode handles fragmented negotiation and escaped IAC bytes, accepts
BINARY and suppress-go-ahead, refuses other options, and discards
subnegotiation. It does not implement terminal-type negotiation or NVT
text/newline conversion. For transparent arbitrary bytes, use `AT+NET=0`
before dialing. Neither mode performs PETSCII/ASCII conversion.

## Transport, safety, and failures

VICE and the native modem worker exchange IP232 data over a private Unix
socket pair. Keeping this boundary preserves VICE's existing serial timing.
There is no IP232 TCP listener and no incoming-call listener.

All core calls remain on the emulation thread. The adapter does bounded,
nonblocking reads and writes. The network worker owns modem state, sockets,
and fixed-size 64 KiB transmit queues. Slow remote receivers apply bounded
backpressure; a full queue is a visible failure, never silent byte loss.
No DNS lookup, connect, blocking I/O, or worker lock can stall a live frame.

DNS runs in a separate self-owned job with no host/core pointer or socket.
There is at most one unresolved job per modem. Hangup, reset, and dial
timeout invalidate its generation so a late result cannot start a call.
Until that job completes, a new dial returns `ERROR` rather than queueing
more resolvers. Shutdown joins only the nonblocking network worker; it
does not wait for libc DNS to finish. A leftover DNS job frees its own
memory if it completes before process exit.

Each resolved address may be attempted once within the dial deadline.
There is no reconnection or redial after a call fails. Remote disconnect
leaves the modem available for another explicit dial. A full local queue,
closed private transport, or exited worker disables the modem and emits
one host error; the C64 continues offline. Reset resets the emulated
serial interface and normally hangs up via DTR; `&D0` overrides hangup.

Outbound calls can reach internet or LAN destinations accessible to the
host. This is not a network sandbox or destination allowlist. Terminal
traffic and credentials are not copied to logs. TCP/Telnet is unencrypted;
avoid sending sensitive passwords.

## Validation

After building, run:

```bash
python3 scripts/test-native-modem.py
python3 scripts/test-modem.py
```

The native tests cover commands, binary framing, Telnet, guarded escape,
DTR, connection failure, backpressure, late DNS, and bounded shutdown.
The real-core tests cover split IP232 frames, literal escapes, bounded
adapter backpressure, loopback dialing through real C64 serial hardware,
reset, default-off behavior, absence of child processes, and shutdown.

Tests use local sockets and disposable system, output, software, and
storage directories. They never call a public service or modify saved
disks. Real-core coverage uses a BASIC serial program; full interactive
CCGMS Future and Novaterm compatibility is not yet validated.
