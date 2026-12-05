#!/usr/bin/env python3
"""Check pixel recognition against BASIC on a locally built VICE core."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import time

from capture import RemoteError, request
from controller import Controller


def wait_for(process, probe):
    limit = time.monotonic() + 10
    while time.monotonic() < limit:
        assert process.poll() is None, "Host stopped unexpectedly"
        value = probe()
        if value:
            return value
        time.sleep(0.05)
    raise AssertionError("Expected screen did not appear")


def wait_text(process, controller, matches):
    def probe():
        try:
            reply = controller.screen_text()
        except RemoteError as error:
            if str(error) in ("NoVideoFrame", "UnrecognizedTextScreen"):
                return None
            raise
        rows = reply["screen_text"]["rows"]
        assert len(rows) == 25 and all(len(row) == 40 for row in rows)
        return reply if matches([row.rstrip() for row in rows]) else None

    return wait_for(process, probe)


def run(charset):
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="c64-text-") as temporary:
        directory = Path(temporary)
        originals = directory / "originals"
        originals.mkdir()
        disk = originals / "test.d64"
        # c1541 maps lowercase input to unshifted PETSCII for the label.
        subprocess.run(["c1541", "-format", "pixel test,01", "d64", str(disk)],
                       check=True, stdout=subprocess.DEVNULL)
        socket = directory / "host.sock"
        environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                           SDL_AUDIODRIVER="dummy")
        command = [
            "./zig-out/bin/c64-host", "--mute", "--socket", str(socket),
            "--disks", str(originals), "--disk-state", str(directory / "work"),
            "--output", str(directory / "output"),
        ]
        if charset is not None:
            command.extend(["--text-charset", str(charset)])
        with (directory / "host.log").open("w+") as log:
            process = subprocess.Popen(command, cwd=root, env=environment,
                                       stdout=log, stderr=log)
            try:
                exercise(process, socket)
            except Exception:
                log.seek(0)
                print(log.read())
                raise
            finally:
                process.terminate()
                process.wait(timeout=10)


def exercise(process, socket):
    wait_for(process, socket.exists)
    controller = Controller(socket)
    ready = wait_text(process, controller, lambda rows: "READY." in rows)
    assert ready["screen_text"]["unknown_cells"] == 0

    line = '10 PRINT "X,8,1:42?"'
    controller.type(line + "\nLIST\n")
    listing = wait_text(process, controller, lambda rows: rows.count(line) == 2)
    assert listing["screen_text"]["unknown_cells"] == 0
    assert listing["screen_text"]["sequence"] > ready["screen_text"]["sequence"]

    controller.insert_disk(controller.disks()[0]["id"])
    controller.type('LOAD "$",8\n')
    wait_text(process, controller, lambda rows: "LOADING" in rows and
              "READY." in rows[rows.index("LOADING") + 1:])
    controller.type("LIST\n")
    label = '0 "PIXEL TEST      " 01 2A'
    directory = wait_text(process, controller, lambda rows: label in rows)
    assert directory["screen_text"]["unknown_cells"] == 0

    controller.type("PRINT CHR$(14)\n")  # Switch to lowercase/uppercase.
    shifted = wait_text(process, controller, lambda rows: label.lower() in rows)
    assert shifted["screen_text"]["unknown_cells"] == 0

    controller.type("POKE 53265,11\n")  # Blank the display via VIC-II DEN.

    def no_text():
        try:
            controller.screen_text()
        except RemoteError as error:
            assert str(error) == "UnrecognizedTextScreen"
            return True
        return False

    wait_for(process, no_text)
    _, image, audio = controller.observe()
    assert image.startswith(b"\x89PNG") and not audio

    try:
        request(socket, "screen_text", audio_ms=1000)
    except RemoteError as error:
        assert str(error) == "InvalidFields"
    else:
        raise AssertionError("Text requests must not accept audio parameters")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("charset", type=Path, nargs="?",
                        help="Override the local C64 character ROM")
    charset = parser.parse_args().charset
    run(charset.resolve(strict=True) if charset is not None else None)
    print("Pixel text recognition passed: BASIC and both stock font banks")
