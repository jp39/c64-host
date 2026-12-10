# Host validation

After `./scripts/bootstrap.sh`:

```bash
./scripts/check-style.sh
./scripts/zig build test
./scripts/zig build -Doptimize=ReleaseSafe
python3 scripts/test-fetch-mechanical-sounds.py
python3 scripts/test-native-modem.py
```

Real-core tests require the full `./scripts/build.sh` build. Disk/text tests
also need standalone VICE's `c1541` on PATH. All host state and disks are
disposable; never substitute a live socket or saved-disk root.

```bash
python3 scripts/test-capture.py
python3 scripts/test-controls.py
python3 scripts/test-screen-text.py
python3 scripts/test-mechanical-sounds.py
python3 scripts/test-modem.py
python3 scripts/test-sd2iec.py
```

Test fixture overrides: `C64_TEST_CORE`, `C64_TEST_CHARSET`,
`C64_TEST_SYSTEM`, and `C64_TEST_SOUNDS` select read-only provisioned inputs.
Defaults use this host's built core, vendor charset, and installed sounds.
Set C64_TEST_SYSTEM to the installed system directory for licensed JiffyDOS
checks. These are test helpers, not native runtime configuration.

The standalone native modem test uses a C compiler and local sockets. It
covers commands, binary data, Telnet, escape guard times, DTR, backpressure,
and delayed DNS cancellation/shutdown without a core or internet access.

Zig tests cover bounded capture, owned frames/audio, protocol framing,
input deadlines, catalog persistence/protection, reset epochs, and rendering.
The separate resident's scripted-inference acceptance checks validate model
policy and host/session reuse; no npm/Pi/Hermes dependency is needed here.
