#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Disposable real-core SD2IEC loading, live replacement, and reset checks."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from paths import test_arguments
from capture import RemoteError
from controller import Controller
from paths import host_paths

ROOT = Path(__file__).resolve().parents[1]


def screen(controller):
    reply = controller.screen_text()
    return "\n".join(r.rstrip() for r in reply["screen_text"]["rows"])


def ready(process, controller, timeout=40):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        assert process.poll() is None, "Host stopped unexpectedly"
        try:
            text = screen(controller)
            if text.strip().endswith("READY."):
                return text
        except (OSError, RemoteError):
            pass
        time.sleep(0.05)
    raise AssertionError("C64 did not return to READY:\n" + screen(controller))


def command(process, controller, text):
    controller.type(text + "\n")
    result = ready(process, controller)
    print("Completed:", text.splitlines()[-1], flush=True)
    return result


def reject(controller, operation, expected, **parameters):
    try:
        controller.command(operation, **parameters)
    except RemoteError as error:
        assert expected in str(error), error
    else:
        raise AssertionError(f"Accepted {operation}")


def exercise(process, c, firmware):
    banner = ready(process, c)
    assert ("JIFFYDOS V6.01" in banner) == (firmware == "jiffydos")
    assert c.status()["drive"] == "1541"
    assert c.status()["sd2iec_available"]
    disk = next(d for d in c.disks() if (d["label"] or "").endswith(".d64"))
    storage = next(d for d in c.disks() if d["label"] is None)
    card = next(d for d in c.disks() if (d["label"] or "").endswith("card.img"))
    other = next(d for d in c.disks()
                 if (d["label"] or "").endswith("other.img"))
    reject(c, "insert_disk", "WrongMediaForDrive", disk_id=card["id"])
    c.insert_disk(disk["id"])
    command(process, c, "A=123:POKE49406,77")

    c.select_drive("sd2iec")
    c.select_drive("sd2iec")  # Already-selected equipment is a no-op.
    state = c.status()
    assert state["drive"] == "sd2iec"
    assert state["inserted_disk_id"] is None
    c.insert_disk(card["id"], readonly=False)
    assert c.status()["inserted_disk_id"] == card["id"]
    result = command(process, c, "PRINT A;PEEK(49406)")
    assert " 123  77" in result, result
    reject(c, "insert_disk", "WrongMediaForDrive", disk_id=storage["id"])
    assert c.status()["inserted_disk_id"] == card["id"]

    result = command(process, c, 'LOAD "$",8')
    assert "ERROR" not in result, result
    result = command(process, c, "LIST")
    assert "PROBE" in result, result
    command(process, c, "PRINT CHR$(147)")
    started = time.monotonic()
    result = command(process, c, 'LOAD "PROBE.PRG",8,1')
    elapsed = time.monotonic() - started
    assert "ERROR" not in result, result
    result = command(process, c, 'LOAD "VERIFY.PRG",8,1')
    assert "ERROR" not in result, result
    # LOAD to $C000 moves BASIC's variable pointer beyond usable memory.
    command(process, c, "NEW")
    command(process, c, "PRINT CHR$(147)")
    result = command(process, c, "SYS49152:PRINT PEEK(49407)")
    assert "\n 1\n" in result, result
    command(process, c, "PRINT CHR$(147)")
    result = command(process, c, "POKE17000,0:SYS49152:PRINT PEEK(49407)")
    assert "\n 0\n" in result, result
    command(process, c, 'SAVE "DENIED",8')
    # The stock KERNAL does not report DOS errors from SAVE; inspect DOS.
    result = command(process, c,
                     "10 OPEN15,8,15:INPUT#15,E:PRINT E:CLOSE15\nRUN")
    assert "\n 26\n" in result, result

    # Card replacement must not leave the previous FAT directory cached.
    c.insert_disk(other["id"])
    assert c.status()["inserted_disk_id"] == other["id"]
    command(process, c, 'LOAD "$",8')
    result = command(process, c, "LIST")
    assert "SECOND.PRG" in result, result
    c.eject_disk()
    assert c.status()["inserted_disk_id"] is None
    c.reset()
    ready(process, c)
    result = command(process, c, 'LOAD "$",8')
    assert "ERROR" in result, result
    c.insert_disk(card["id"])
    assert c.status()["inserted_disk_id"] == card["id"]
    command(process, c, "PRINT CHR$(147)")

    command(process, c, "NEW")
    command(process, c, "B=456:POKE49406,88")
    c.select_drive("1541")
    c.select_drive("1541")
    assert c.status()["inserted_disk_id"] == disk["id"]
    result = command(process, c, "PRINT B;PEEK(49406)")
    assert " 456  88" in result, result
    result = command(process, c, 'LOAD "FLOPPY",8,1')
    assert "ERROR" not in result, result

    # Reset with the card selected and a remembered, ejected floppy.
    c.eject_disk()
    c.select_drive("sd2iec")
    before = c.status()["epoch"]
    c.reset()
    ready(process, c)
    assert c.status()["drive"] == "sd2iec"
    assert c.status()["epoch"] == before + 1
    assert c.status()["inserted_disk_id"] == card["id"]
    result = command(process, c, 'LOAD "$",8')
    assert "ERROR" not in result, result
    c.select_drive("1541")
    assert c.status()["inserted_disk_id"] is None
    c.insert_disk(disk["id"])
    c.reset()
    ready(process, c)
    assert c.status()["drive"] == "1541"
    assert c.status()["inserted_disk_id"] == disk["id"]
    result = command(process, c, 'LOAD "FLOPPY",8,1')
    assert "ERROR" not in result, result
    return elapsed


def run(args):
    with tempfile.TemporaryDirectory(prefix="c64-sd2iec-") as temporary:
        directory = Path(temporary)
        print("Disposable root:", directory, flush=True)
        system = directory / "system/vice"
        system.mkdir(parents=True)
        for source in (host_paths()["system"] / "vice").glob("JiffyDOS*.bin"):
            shutil.copyfile(source, system / source.name)
        for name in ("software", "storage", "saves"):
            (directory / name).mkdir()

        image = directory / "software/card.img"
        with image.open("xb") as file:
            file.truncate(16 * 1024 * 1024)
        subprocess.run(["mkfs.fat", "-F", "16", "-n", "SDPROBE", str(image)],
                       check=True, stdout=subprocess.DEVNULL)
        payload = directory / "probe.prg"
        payload.write_bytes(b"\x00\x40" + bytes(range(256)) * 16)
        verifier = directory / "verify.prg"
        # $C000: compare every payload byte; return success at $C0FF.
        verifier.write_bytes(bytes.fromhex(
            "00 c0 a9 00 85 fb a9 40 85 fc a2 10 a0 00 "
            "98 d1 fb d0 0e c8 d0 f8 e6 fc ca d0 f3 "
            "a9 01 8d ff c0 60 a9 00 8d ff c0 60"
        ))
        for file in (payload, verifier):
            subprocess.run(["mcopy", "-i", str(image), str(file),
                            "::" + file.name.upper()], check=True)
        disk = directory / "software/probe.d64"
        subprocess.run(["c1541", "-format", "floppy,01", "d64", str(disk),
                        "-write", str(payload), "floppy"],
                       check=True, stdout=subprocess.DEVNULL)
        other = directory / "software/other.img"
        shutil.copyfile(image, other)
        subprocess.run(["mren", "-i", str(other),
                        "::PROBE.PRG", "::SECOND.PRG"], check=True)
        other_hash = hashlib.sha256(other.read_bytes()).digest()
        original = hashlib.sha256(image.read_bytes()).digest()
        disk_hash = hashlib.sha256(disk.read_bytes()).digest()
        times = {}

        for firmware in args.firmware:
            output = directory / firmware
            output.mkdir()
            socket = output / "host.sock"
            launch = [
                str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
                "--core", str(args.build / "vice_x64sc_libretro.so"),
                "--firmware", firmware, "--socket", str(socket),
                "--disks", str(directory / "software"),
                "--storage-disks", str(directory / "storage"), "--mute",
                "--save-dir", str(directory / "saves"),
                "--system-dir", str(directory / "system"),
                "--history-ms", "200", "--output", str(output),
            ]
            environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                               SDL_AUDIODRIVER="dummy")
            with (output / "host.log").open("w+") as log:
                process = subprocess.Popen(launch, cwd=ROOT, env=environment,
                                           stdout=log, stderr=log)
                try:
                    times[firmware] = exercise(process, Controller(socket),
                                               firmware)
                except Exception:
                    log.seek(0)
                    print(log.read(), flush=True)
                    raise
                finally:
                    process.terminate()
                    process.wait(timeout=10)
                assert process.returncode == 0

            assert hashlib.sha256(image.read_bytes()).digest() == original
            assert hashlib.sha256(disk.read_bytes()).digest() == disk_hash
            assert hashlib.sha256(other.read_bytes()).digest() == other_hash
            assert not list((directory / "storage").glob("*.d64"))
        print("PASS: live switching, RAM continuity, 4 KiB verification,")
        print("write protection and reset intent; card and floppy unchanged")
        if set(times) == {"stock", "jiffydos"}:
            assert times["stock"] / times["jiffydos"] > 2, times
        print("Load times including typing:", times)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path,
                        default=ROOT / "zig-out/lib/c64-host")
    parser.add_argument("--firmware", nargs="+", default=["stock", "jiffydos"])
    run(parser.parse_args())
