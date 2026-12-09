#!/usr/bin/env python3
"""Check licensed JiffyDOS boot, disk I/O, reset, and load acceleration."""

from contextlib import contextmanager
import hashlib
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import time

from paths import test_arguments
from capture import RemoteError
from controller import Controller
from paths import host_paths


ROOT = Path(__file__).resolve().parents[1]


def wait_ready(process, controller, timeout=60):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        assert process.poll() is None, "Host stopped unexpectedly"
        try:
            reply = controller.screen_text()
            rows = [r.rstrip() for r in reply["screen_text"]["rows"]]
            nonempty = [r for r in rows if r]
            if nonempty and nonempty[-1] == "READY.":
                return rows
        except (OSError, RemoteError):
            pass  # Socket/video may not exist during startup or reset.
        time.sleep(0.05)
    raise AssertionError("C64 did not return to READY")


@contextmanager
def host(directory, collection, firmware):
    output = directory / firmware
    output.mkdir()
    socket = output / "host.sock"
    command = [
        str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
        "--firmware", firmware,
        "--socket", str(socket), "--disks", str(directory / "software"),
        "--storage-disks", str(collection),
        "--mute", "--save-dir", str(directory / "saves"),
        "--system-dir", str(directory / "system"),
        "--history-ms", "200", "--output", str(output),
    ]
    environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                       SDL_AUDIODRIVER="dummy")
    with (output / "host.log").open("w+") as log:
        process = subprocess.Popen(command, cwd=ROOT, env=environment,
                                   stdout=log, stderr=log)
        try:
            yield process, Controller(socket)
        except Exception:
            log.seek(0)
            print(log.read())
            raise
        finally:
            process.terminate()
            process.wait(timeout=10)
        assert process.returncode == 0


def run():
    with tempfile.TemporaryDirectory(prefix="c64-jiffydos-") as temporary:
        directory = Path(temporary)
        # Missing assets must fail before boot, not silently use stock.
        rejected = subprocess.run([
            str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
            "--firmware", "jiffydos",
            "--system-dir", str(directory / "missing-system"),
        ], cwd=directory, capture_output=True, text=True, timeout=5)
        assert rejected.returncode != 0
        assert "JiffyDosUnavailable" in rejected.stderr

        # Tests use owned ROM copies, never write the installed asset tree.
        system = directory / "system/vice"
        system.mkdir(parents=True)
        for source in (host_paths()["system"] / "vice").glob("JiffyDOS*.bin"):
            shutil.copyfile(source, system / source.name)

        collection = directory / "disks"
        collection.mkdir()
        storage_id = (
            "dc56061c52ac3f38d99d57938641d8b0e145166442e94cf9982081920a8b67ec")
        disk = collection / f"{storage_id}.d64"
        payload = directory / "speed.prg"
        # Ordinary disk-loaded data at $4000, outside BASIC and screen RAM.
        payload.write_bytes(b"\x00\x40" + bytes(range(256)) * 32)
        subprocess.run([
            "c1541", "-format", "speed,01", "d64", str(disk),
            "-write", str(payload), "speed",
        ], check=True, stdout=subprocess.DEVNULL)
        original_hash = hashlib.sha256(disk.read_bytes()).digest()
        times = {}

        for firmware in ("stock", "jiffydos"):
            with host(directory, collection, firmware) as (process, c):
                rows = wait_ready(process, c)
                banner = any("JIFFYDOS V6.01" in row for row in rows)
                assert banner == (firmware == "jiffydos")
                assert c._request("status")["firmware"] == firmware
                c.insert_disk(c.disks()[0]["id"])
                c.type("PRINT CHR$(147)\n")
                wait_ready(process, c)

                # Include equal keyboard-entry overhead in both timings.
                started = time.monotonic()
                c.type('LOAD "SPEED",8,1\n')
                rows = wait_ready(process, c)
                times[firmware] = time.monotonic() - started
                assert not any("ERROR" in row for row in rows)

                if firmware == "jiffydos":
                    c.type('10 PRINT "JIFFY SAVE"\nSAVE "CHECK",8\n')
                    rows = wait_ready(process, c)
                    assert not any("ERROR" in row for row in rows)
                    c.reset()
                    rows = wait_ready(process, c)
                    assert any("JIFFYDOS V6.01" in row for row in rows)
                    assert c.status()["inserted_disk_id"] is not None
                    c.type('LOAD "CHECK",8\n')
                    wait_ready(process, c)
                    c.type("RUN\n")
                    rows = wait_ready(process, c)
                    assert "JIFFY SAVE" in rows

            current_hash = hashlib.sha256(disk.read_bytes()).digest()
            if firmware == "stock":
                assert current_hash == original_hash
            else:
                assert current_hash != original_hash

        ratio = times["stock"] / times["jiffydos"]
        assert ratio > 2, f"No substantial load acceleration: {times}"
        print(f"PASS: stock {times['stock']:.2f}s; "
              f"JiffyDOS {times['jiffydos']:.2f}s; {ratio:.1f}x faster "
              "including typing; direct save/reset/reload verified")


if __name__ == "__main__":
    run()
