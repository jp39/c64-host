#!/usr/bin/env python3
"""Check private IP232 transport and real-core dialling without the internet.

Requires ./scripts/build.sh. All host state and disks are disposable.
"""

from contextlib import contextmanager
import ctypes
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest

from paths import test_arguments
from capture import RemoteError
from controller import Controller


ROOT = Path(__file__).resolve().parents[1]
HOST = ROOT / "zig-out/bin/c64-host"


def wait_for(check, seconds=15):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(0.05)
    raise AssertionError("Timed out waiting for modem test condition")


def children(pid):
    path = Path(f"/proc/{pid}/task/{pid}/children")
    return [int(value) for value in path.read_text().split()]


class AdapterTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="modem-adapter-")
        cls.addClassCleanup(cls.directory.cleanup)
        directory = Path(cls.directory.name)
        stub = directory / "resources.c"
        stub.write_text("int resources_set_int(const char *n, int v) "
                        "{ (void)n; (void)v; return 0; }\n")
        vice = ROOT / "vendor/vice-libretro"
        includes = [vice / "vice/src", vice / "vice/src/rs232drv",
                    vice / "include", vice / "libretro-common/include"]
        library = directory / "adapter.so"

        subprocess.run([
            "cc", "-shared", "-fPIC", "-DHAVE_CONFIG_H", "-D__LIBRETRO__",
            *[f"-I{path}" for path in includes],
            str(ROOT / "src/vice_modem.c"), str(stub), "-o", str(library),
        ], check=True)
        cls.api = ctypes.CDLL(str(library))

    def setUp(self):
        self.local, self.peer = socket.socketpair()
        self.addCleanup(self.local.close)
        self.addCleanup(self.peer.close)
        self.assertEqual(self.api.c64_host_modem_attach(self.local.fileno()), 0)
        self.assertEqual(self.api.rs232net_open(0), 0)
        self.peer.settimeout(1)

    def receive(self):
        byte = ctypes.c_ubyte(123)
        count = self.api.rs232net_getc(0, ctypes.byref(byte))
        return count, byte.value

    def test_fragmented_controls_and_literal_escape(self):
        self.peer.sendall(b"\xff")

        self.assertEqual(self.receive(), (0, 123))
        self.assertEqual(self.api.c64_host_modem_failed(), 0)

        self.peer.sendall(b"\x03A\xff")

        self.assertEqual(self.receive(), (1, ord("A")))
        self.assertEqual(self.receive(), (0, 123))
        self.assertEqual(self.api.rs232net_set_status(0, 2), 0)
        self.assertEqual(self.peer.recv(2), b"\xff\x01")
        self.assertEqual(self.api.rs232net_get_status(0), 15)

        self.peer.sendall(b"\xff")

        self.assertEqual(self.receive(), (1, 255))

    def test_output_reset_and_device_selection(self):
        self.assertEqual(self.api.rs232net_open(1), -1)
        self.assertEqual(self.api.rs232net_putc(0, 255), 0)
        self.assertEqual(self.peer.recv(2), b"\xff\xff")
        self.assertEqual(self.api.rs232net_set_status(0, 2), 0)
        self.assertEqual(self.peer.recv(2), b"\xff\x01")

        self.api.rs232net_reset()

        self.assertEqual(self.peer.recv(2), b"\xff\x00")
        self.assertEqual(self.api.rs232net_open(0), 0)
        self.assertEqual(self.api.rs232net_putc(0, ord("A")), 0)
        self.assertEqual(self.peer.recv(1), b"A")

    def test_closed_peer_and_backpressure_fail_without_waiting(self):
        self.peer.close()

        self.assertEqual(self.receive(), (0, 123))
        self.assertEqual(self.api.c64_host_modem_failed(), 1)

        self.local.close()
        self.local, self.peer = socket.socketpair()
        self.addCleanup(self.local.close)
        self.addCleanup(self.peer.close)
        self.local.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1024)
        self.api.c64_host_modem_attach(self.local.fileno())
        self.api.rs232net_open(0)
        started = time.monotonic()
        for _ in range(10000):
            if self.api.rs232net_putc(0, 65) != 0:
                break

        self.assertLess(time.monotonic() - started, 1)
        self.assertEqual(self.api.c64_host_modem_failed(), 1)


class HostTest(unittest.TestCase):
    @contextmanager
    def host(self, root, modem=True):
        command = [str(HOST), *test_arguments(),
                   "--firmware", "stock", "--mute",
                   "--socket", str(root / "host.sock"),
                   "--disks", str(root / "software"),
                   "--storage-disks", str(root / "disks"),
                   "--system-dir", str(root / "system"),
                   "--save-dir", str(root / "saves"),
                   "--output", str(root / "output"),
                   "--no-keyboard-sound", "--no-joystick-sound",
                   "--no-power-sound"]
        if modem:
            command.append("--modem")
        env = dict(os.environ, SDL_VIDEODRIVER="dummy",
                   SDL_AUDIODRIVER="dummy", C64_TEST_API_TOKEN="not-in-child")
        with (root / "host.log").open("w+") as log:
            process = subprocess.Popen(command, cwd=ROOT, env=env,
                                       stdout=log, stderr=log)
            controller = Controller(root / "host.sock")
            try:
                wait_for(lambda: self.screen_contains(controller, "READY."))
                yield process, controller
            except Exception:
                try:
                    print(controller.screen_text()["screen_text"]["rows"])
                except (OSError, RemoteError):
                    pass
                log.seek(0)
                print(log.read())
                raise
            finally:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=10)
            self.assertEqual(process.returncode, 0)

    @staticmethod
    def screen_contains(controller, text):
        try:
            rows = controller.screen_text()["screen_text"]["rows"]
            return any(text in row for row in rows)
        except (OSError, RemoteError):
            return False

    def test_dial_reset_and_child_failure(self):
        with tempfile.TemporaryDirectory(prefix="modem-host-") as temp:
            root = Path(temp)
            server = socket.socket()
            self.addCleanup(server.close)
            server.bind(("127.0.0.1", 0))
            server.listen()
            # Typing a BASIC program is paced like a real keyboard.
            server.settimeout(60)
            port = server.getsockname()[1]
            stop = threading.Event()
            accepted = threading.Event()
            errors = []

            def bbs():
                try:
                    with server.accept()[0] as connection:
                        accepted.set()
                        # Leave time for the BASIC terminal to finish the
                        # dial command before the service sends its banner.
                        time.sleep(1)
                        for byte in b"LOCAL MODEM TEST\r\n":
                            connection.sendall(bytes([byte]))
                            time.sleep(0.03)
                        stop.wait(15)
                except Exception as error:
                    errors.append(error)

            worker = threading.Thread(target=bbs, daemon=True)
            worker.start()
            try:
                with self.host(root) as (process, controller):
                    modem_pid = children(process.pid)[0]
                    environ = Path(f"/proc/{modem_pid}/environ").read_bytes()
                    self.assertNotIn(b"not-in-child", environ)
                    # No host catalog lock or control socket is inherited.
                    fds = Path(f"/proc/{modem_pid}/fd")
                    targets = [os.readlink(fd) for fd in fds.iterdir()]
                    self.assertFalse(any(".lock" in p for p in targets))
                    inodes = {p[8:-1] for p in targets
                              if p.startswith("socket:[")}
                    tcp = Path("/proc/net/tcp").read_text().splitlines()[1:]
                    listeners = [line.split()[1] for line in tcp
                                 if line.split()[3] == "0A" and
                                 line.split()[9] in inodes]
                    self.assertEqual(len(listeners), 1)
                    self.assertTrue(listeners[0].startswith("0100007F:"))

                    controller.type(
                        '10 OPEN2,2,0,CHR$(8)+CHR$(0)\n'

                        f'20 PRINT#2,"ATDT127.0.0.1:{port}"\n'
                        '30 T=TI:B$=""\n'
                        '40 GET#2,A$:B$=B$+A$:IF TI-T<180 THEN40\n'
                        '50 PRINT B$\nRUN\n')

                    wait_for(lambda: self.screen_contains(
                        controller, "LOCAL MODEM TEST"))
                    self.assertTrue(accepted.is_set())

                    controller.reset()
                    wait_for(lambda: self.screen_contains(controller, "READY."))
                    controller.type(
                        '10 OPEN2,2,0,CHR$(8)+CHR$(0)\n'
                        '20 PRINT#2,"AT"\n'
                        '30 T=TI:B$=""\n'
                        '40 GET#2,A$:B$=B$+A$:IF TI-T<180 THEN40\n'
                        '50 PRINT B$\nRUN\n')

                    wait_for(lambda: self.screen_contains(controller, "OK"))
                    os.kill(modem_pid, signal.SIGKILL)
                    wait_for(lambda: "Modem failed" in
                             (root / "host.log").read_text())

                    self.assertIsNone(process.poll())
                    self.assertEqual(children(process.pid), [])
                    # Input/reset still work, and no new modem is spawned.
                    controller.reset()
                    wait_for(lambda: self.screen_contains(controller, "READY."))
                    self.assertEqual(children(process.pid), [])
            finally:
                stop.set()
                worker.join(timeout=16)
            self.assertEqual(errors, [])

    def test_normal_shutdown_and_default_off(self):
        for modem in (True, False):
            with self.subTest(modem=modem):
                with tempfile.TemporaryDirectory(prefix="modem-shutdown-") as t:
                    root = Path(t)
                    with self.host(root, modem) as (process, _):
                        owned = children(process.pid)
                        self.assertEqual(len(owned), int(modem))

                    for pid in owned:
                        self.assertFalse(Path(f"/proc/{pid}").exists())

    def test_startup_failures_are_explicit(self):
        with tempfile.TemporaryDirectory(prefix="modem-startup-") as temp:
            root = Path(temp)
            binary = root / "zig-out/bin/c64-host"
            binary.parent.mkdir(parents=True)
            shutil.copy2(HOST, binary)

            modem = root / "zig-out/libexec/c64-host/tcpser"
            modem.parent.mkdir(parents=True)
            child_pid = root / "child.pid"
            scenarios = [
                ("missing", None, "ModemUnavailable"),
                ("exited", "exit 7", "Modem"),
                ("unresponsive", "exec /bin/sleep 60", "ModemStartupTimeout"),
            ]
            for name, body, expected in scenarios:
                with self.subTest(name=name):
                    if body:
                        modem.write_text(
                            f"#!/bin/sh\necho $$ > '{child_pid}'\n{body}\n")
                        modem.chmod(0o755)

                    result = subprocess.run([
                        str(binary), "--modem", "--disks",
                        str(root / "software"), "--system-dir",
                        str(root / "system"), "--save-dir",
                        str(root / "saves"), "--output", str(root / "output"),
                    ], cwd=ROOT, capture_output=True, text=True, timeout=10)

                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(expected, result.stderr)
                    if body:
                        pid = child_pid.read_text().strip()
                        self.assertFalse(Path(f"/proc/{pid}").exists())
                    else:
                        self.assertIn("rebuild/install the host", result.stderr)


if __name__ == "__main__":
    unittest.main()
