#!/usr/bin/env python3
"""Test the MIT modem directly; no VICE, downloads, or public network."""

import ctypes
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


class NativeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory(prefix="native-modem-")
        cls.addClassCleanup(cls.directory.cleanup)
        directory = Path(cls.directory.name)
        library = directory / "modem.so"
        resolver = directory / "resolver.c"
        resolver.write_text("""
#undef getaddrinfo
#define _POSIX_C_SOURCE 200809L
#include <netdb.h>
#include <stdatomic.h>
#include <string.h>
#include <time.h>
static atomic_int started, released, finished;
int c64_test_started(void) { return atomic_load(&started); }
int c64_test_finished(void) { return atomic_load(&finished); }
void c64_test_release(void) { atomic_store(&released, 1); }
void c64_test_reset(void) {
    atomic_store(&started, 0);
    atomic_store(&released, 0);
    atomic_store(&finished, 0);
}
int c64_test_resolve(const char *host, const char *service,
                     const struct addrinfo *hints, struct addrinfo **out) {
    if (strcmp(host, "slow.test") == 0) {
        atomic_store(&started, 1);
        while (!atomic_load(&released)) {
            struct timespec delay = {0, 1000000};
            nanosleep(&delay, 0);
        }
        int rc = getaddrinfo("127.0.0.1", service, hints, out);
        atomic_store(&finished, 1);
        return rc;
    }
    return getaddrinfo(host, service, hints, out);
}
""")
        subprocess.run([
            "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-pthread",
            "-shared", "-fPIC", "-Dgetaddrinfo=c64_test_resolve",
            str(ROOT / "src/modem_native.c"), str(resolver),
            "-o", str(library),
        ], check=True)
        cls.api = ctypes.CDLL(str(library))
        cls.api.c64_modem_start.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
        for name in ("running", "terminate", "stop"):
            getattr(cls.api, f"c64_modem_{name}").argtypes = [ctypes.c_void_p]

    def setUp(self):
        self.native = ctypes.c_void_p()
        fd = self.api.c64_modem_start(ctypes.byref(self.native))
        self.assertGreaterEqual(fd, 0)
        self.serial = socket.socket(fileno=fd)
        self.serial.settimeout(2)
        self.data = b""
        self.escape = False
        self.carrier = False
        self.addCleanup(self.cleanup)
        self.serial.sendall(b"\xff\x01")

    def cleanup(self):
        started = time.monotonic()
        self.api.c64_modem_stop(self.native)
        self.serial.close()
        self.assertLess(time.monotonic() - started, 1)

    def receive(self):
        for byte in self.serial.recv(8192):
            if self.escape:
                self.escape = False
                if byte == 255:
                    self.data += b"\xff"
                else:
                    self.carrier = bool(byte & 1)
            elif byte == 255:
                self.escape = True
            else:
                self.data += bytes([byte])

    def expect(self, value):
        deadline = time.monotonic() + 3
        while value not in self.data:
            self.assertLess(time.monotonic(), deadline, self.data)
            self.receive()
        end = self.data.index(value) + len(value)
        self.data = self.data[end:]

    def command(self, value, response=b"\r\nOK\r\n"):
        self.serial.sendall(value + b"\r")
        self.expect(response)

    def dial(self, telnet=False):
        if not telnet:
            self.command(b"AT+NET=0")
        server = socket.socket()
        self.addCleanup(server.close)
        server.bind(("127.0.0.1", 0))
        server.listen()
        server.settimeout(3)
        port = server.getsockname()[1]
        self.serial.sendall(f"ATDT127.0.0.1:{port}\r".encode())
        connection, _ = server.accept()
        connection.settimeout(3)
        self.addCleanup(connection.close)
        self.expect(b"CONNECT 1200\r\n")
        self.assertTrue(self.carrier)
        return connection

    @staticmethod
    def read_exact(connection, count):
        data = b""
        while len(data) < count:
            part = connection.recv(count - len(data))
            if not part:
                raise AssertionError(f"Closed after {data!r}")
            data += part
        return data

    def test_commands_editing_limits_and_numeric_results(self):
        self.command(b"AT")
        self.command(b"ATE1")
        self.command(b"ATX4", b"ATX4\r\r\nOK\r\n")
        self.command(b"ATE0")
        self.command(b"ATQ0V1X4&C1&D2&K0S0=0")
        self.command(b"ATS7?", b"\r\n030\r\n\r\nOK\r\n")
        self.command(b"ATS7=0", b"ERROR\r\n")
        self.command(b"ATBAD", b"ERROR\r\n")
        self.command(b"ATX9\x084")
        self.command(b"AT" + b"X" * 600, b"ERROR\r\n")
        self.command(b"AT")
        self.command(b"ATV0", b"0\r")
        self.command(b"AT!", b"4\r")
        self.command(b"ATV1")
        self.command(b"AT&F")
        self.command(b"ATZ")
        self.command(b"ATA", b"NO CARRIER\r\n")

    def test_raw_binary_fragmented_transport_and_remote_disconnect(self):
        connection = self.dial()
        payload = bytes(range(256)) * 4
        # Escape 255 only on the private IP232 side, not on raw TCP.
        for byte in payload:
            frame = bytes([byte]) * (2 if byte == 255 else 1)
            self.serial.sendall(frame)
        self.assertEqual(self.read_exact(connection, len(payload)), payload)
        connection.sendall(payload)
        self.expect(payload)
        connection.close()
        self.expect(b"NO CARRIER\r\n")
        self.assertFalse(self.carrier)
        self.command(b"AT")
        self.assertEqual(self.api.c64_modem_running(self.native), 1)

    def test_telnet_fragmentation_options_and_literal_iac(self):
        connection = self.dial(telnet=True)
        for byte in b"\xff\xfb\x00\xff\xfd\x03\xff\xfd\x18":
            connection.sendall(bytes([byte]))
        self.assertEqual(self.read_exact(connection, 9),
                         b"\xff\xfd\x00\xff\xfb\x03\xff\xfc\x18")
        # Repeated enabled options must not cause negotiation loops.
        connection.sendall(b"\xff\xfb\x00\xff\xfd\x03")
        self.serial.sendall(b"sentinel")
        self.assertEqual(self.read_exact(connection, 8), b"sentinel")
        connection.sendall(b"\xff\xfc\x00\xff\xfe\x03")
        self.assertEqual(self.read_exact(connection, 6),
                         b"\xff\xfe\x00\xff\xfc\x03")
        connection.sendall(b"A\xff\xfa\x18hidden\xff\xf0B\xff\xffC")
        self.expect(b"AB\xffC")
        self.serial.sendall(b"X\xff\xffY")
        self.assertEqual(self.read_exact(connection, 4), b"X\xff\xffY")

    def test_escape_guard_resume_and_hangup(self):
        self.command(b"ATS12=5")  # 100 ms guard time.
        connection = self.dial()
        self.serial.sendall(b"a+++b")
        self.assertEqual(self.read_exact(connection, 5), b"a+++b")
        time.sleep(0.15)
        self.serial.sendall(b"++")
        self.assertEqual(self.read_exact(connection, 2), b"++")
        time.sleep(0.15)
        self.serial.sendall(b"+++")
        self.expect(b"\r\nOK\r\n")
        self.command(b"AT")
        self.command(b"ATO", b"CONNECT 1200\r\n")
        self.serial.sendall(b"back online")
        self.assertEqual(self.read_exact(connection, 11), b"back online")
        time.sleep(0.15)
        self.serial.sendall(b"+++")
        self.expect(b"\r\nOK\r\n")
        self.command(b"ATH")
        self.assertEqual(connection.recv(1), b"")
        self.assertFalse(self.carrier)

    def test_dtr_hangup_and_refused_connection(self):
        connection = self.dial()
        self.serial.sendall(b"\xff")
        time.sleep(0.03)
        self.serial.sendall(b"\x00")
        self.expect(b"NO CARRIER\r\n")
        self.assertEqual(connection.recv(1), b"")
        self.serial.sendall(b"\xff\x01")
        self.command(b"AT")
        server = socket.socket()
        server.bind(("127.0.0.1", 0))
        port = server.getsockname()[1]
        server.close()
        self.command(f"ATDT127.0.0.1:{port}".encode(), b"NO CARRIER\r\n")
        self.command(b"ATDT127.0.0.1:99999", b"ERROR\r\n")
        self.command(b"ATDT[::1", b"ERROR\r\n")
        self.command(b"AT")

    def test_dtr_ignore_and_quiet(self):
        self.command(b"AT&D0")
        connection = self.dial()
        self.serial.sendall(b"\xff\x00still connected")
        self.assertEqual(self.read_exact(connection, 15), b"still connected")
        connection.close()
        self.expect(b"NO CARRIER\r\n")
        self.serial.sendall(b"ATQ1\rAT\rATQ0\r")
        self.expect(b"\r\nOK\r\n")
        self.assertEqual(self.data, b"")

    def wait_flag(self, name):
        deadline = time.monotonic() + 2
        while not getattr(self.api, name)():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.005)

    def test_late_dns_cannot_revive_timed_out_call(self):
        self.api.c64_test_reset()
        server = socket.socket()
        self.addCleanup(server.close)
        server.bind(("127.0.0.1", 0))
        server.listen()
        server.settimeout(0.15)
        self.command(b"ATS7=1")
        port = server.getsockname()[1]
        try:
            self.serial.sendall(f"ATDTslow.test:{port}\r".encode())
            self.wait_flag("c64_test_started")
            self.expect(b"NO CARRIER\r\n")
            self.command(b"AT")
            # No unbounded resolver queue while an old job is stuck.
            self.command(b"ATDT127.0.0.1:23", b"ERROR\r\n")
        finally:
            self.api.c64_test_release()
        self.wait_flag("c64_test_finished")
        with self.assertRaises(socket.timeout):
            server.accept()
        self.command(b"AT")
        # A fresh call works once the cancelled job has been discarded.
        self.dial()

    def test_shutdown_does_not_wait_for_dns(self):
        self.api.c64_test_reset()
        native = ctypes.c_void_p()
        fd = self.api.c64_modem_start(ctypes.byref(native))
        self.assertGreaterEqual(fd, 0)
        serial = socket.socket(fileno=fd)
        try:
            serial.sendall(b"ATDTslow.test:23\r")
            self.wait_flag("c64_test_started")
            started = time.monotonic()
            self.api.c64_modem_stop(native)
            native = None
            self.assertLess(time.monotonic() - started, 0.5)
        finally:
            if native:
                self.api.c64_modem_stop(native)
            serial.close()
            self.api.c64_test_release()
        self.wait_flag("c64_test_finished")

    def test_closed_transport_stops_worker(self):
        self.serial.shutdown(socket.SHUT_RDWR)
        deadline = time.monotonic() + 1
        while self.api.c64_modem_running(self.native):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.01)

    def test_serial_backpressure_is_bounded_and_visible(self):
        self.serial.setblocking(False)
        deadline = time.monotonic() + 3
        while self.api.c64_modem_running(self.native):
            self.assertLess(time.monotonic(), deadline)
            try:
                self.serial.send(b"AT\r" * 1000)
            except BlockingIOError:
                time.sleep(0.001)
            except BrokenPipeError:
                break
        self.assertEqual(self.api.c64_modem_running(self.native), 0)


if __name__ == "__main__":
    unittest.main()
