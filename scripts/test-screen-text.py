#!/usr/bin/env python3
"""Check pixel recognition against BASIC on a locally built VICE core."""

import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import time

from paths import test_arguments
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


def run(charset, commentary=False):
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="c64-text-") as temporary:
        directory = Path(temporary)
        collection = directory / "collection"
        collection.mkdir()
        disk = collection / "test.d64"
        # c1541 maps lowercase input to unshifted PETSCII for the label.
        subprocess.run(["c1541", "-format", "pixel test,01", "d64", str(disk)],
                       check=True, stdout=subprocess.DEVNULL)
        socket = directory / "host.sock"
        environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                           SDL_AUDIODRIVER="dummy")
        command = [
            "./zig-out/bin/c64-host", *test_arguments(),
            "--mute", "--socket", str(socket),
            "--disks", str(collection),
            "--storage-disks", str(directory / "storage"),
            "--save-dir", str(directory / "saves"),
            "--system-dir", str(directory / "system"),
            "--output", str(directory / "output"),
        ]
        if commentary:
            command.append("--commentary")
        if charset is not None:
            command.extend(["--text-charset", str(charset)])
        with (directory / "host.log").open("w+") as log:
            process = subprocess.Popen(command, cwd=root, env=environment,
                                       stdout=log, stderr=log)
            try:
                exercise(process, socket, commentary)
            except Exception:
                log.seek(0)
                print(log.read())
                raise
            finally:
                process.terminate()
                process.wait(timeout=10)


def exercise(process, socket, commentary):
    wait_for(process, socket.exists)
    controller = Controller(socket)
    ready = wait_text(process, controller, lambda rows: "READY." in rows)
    assert set(ready["screen_text"]) == {
        "rows", "encoding", "captured_ns", "sequence",
    }
    assert all("~" not in row for row in ready["screen_text"]["rows"])

    # Public captions are opt-in and never contaminate machine captures.
    if commentary:
        before, _, _ = request(socket, "observe", audio_ms=0)
        caption = ("# Hello spectator\n\n**Bold** and *italic*: caf\u00e9\n"
                   "- `LOAD` & <literal>\n\n" + "Long reply. " * 400)
        reply, image, sound = request(socket, "commentary", text=caption,
                                      model="test-model", reply=1)
        assert reply["ok"] and image == b"" and sound == b""
        time.sleep(0.1)
        after, _, _ = request(socket, "observe", audio_ms=0)
        assert after["image"]["width"] == before["image"]["width"]
        assert after["image"]["height"] == before["image"]["height"]
        unchanged = controller.screen_text()["screen_text"]["rows"]
        assert unchanged == ready["screen_text"]["rows"]

        for parameters, expected in [
            ({"text": "x" * 8193}, "CommentaryTooLong"),
            ({"text": "ok", "model": "x" * 129},
             "InvalidCommentaryModel"),
            ({"text": "ok", "model": "bad\nlabel"},
             "InvalidCommentaryModel"),
            ({"text": "\u001b"}, "InvalidCommentary"),
            ({"text": "ok", "duration_ms": 1}, "InvalidFields"),
            ({}, "MissingText"),
        ]:
            try:
                request(socket, "commentary", **parameters)
            except RemoteError as error:
                assert str(error) == expected, str(error)
            else:
                raise AssertionError("Invalid commentary accepted")
        request(socket, "commentary", text="")
    else:
        try:
            request(socket, "commentary", text="Hello spectator")
        except RemoteError as error:
            assert str(error) == "CommentaryDisabled", str(error)
        else:
            raise AssertionError("Commentary must be opt-in")
    line = '10 PRINT "X,8,1:42?"'
    controller.type(line + "\nLIST\n")
    listing = wait_text(process, controller, lambda rows: rows.count(line) == 2)
    assert all("~" not in row for row in listing["screen_text"]["rows"])
    assert listing["screen_text"]["sequence"] > ready["screen_text"]["sequence"]

    controller.insert_disk(controller.disks()[0]["id"])
    controller.type('LOAD "$",8\n')
    wait_text(process, controller, lambda rows: "LOADING" in rows and
              "READY." in rows[rows.index("LOADING") + 1:])
    controller.type("LIST\n")
    label = '0 "PIXEL TEST      " 01 2A'
    directory = wait_text(process, controller, lambda rows: label in rows)
    assert all("~" not in row for row in directory["screen_text"]["rows"])

    # Screen codes, not PETSCII bytes: common symbols and a supplementary
    # Unicode fragment. The normal request always returns Unicode.
    controller.type('PRINT CHR$(147):PRINT "SYMBOLS"\n'
                    'POKE1064,28:POKE1065,30:POKE1066,31\n'
                    'POKE1067,83:POKE1068,112:POKE1069,68\n')

    def symbols():
        reply = controller.screen_text()
        rows = reply["screen_text"]["rows"]
        assert all(len(row) == 40 for row in rows)
        expected = "\u00a3\u2191\u2190\u2665\u250c\U0001fb77"
        assert rows[1].startswith(expected), repr(rows[:7])
        return reply

    wait_for(process, symbols)

    # Restore the directory listing before testing the other font bank.
    controller.type("PRINT CHR$(147):LIST\n")
    controller.type("PRINT CHR$(14)\n")  # Switch to lowercase/uppercase.
    shifted = wait_text(process, controller, lambda rows: label.lower() in rows)
    assert all("~" not in row for row in shifted["screen_text"]["rows"])

    # Lowercase/uppercase bank symbols include a checkmark at code 122,
    # unlike the corner fragment at that position in uppercase/graphics.
    controller.type('PRINT CHR$(147):PRINT "lowercase"\n'
                    'POKE1064,122:POKE1065,28:POKE1066,118\n')
    lower = controller.screen_text()["screen_text"]
    assert lower["rows"][1].startswith("\u2713\u00a3\U0001fb88"), lower
    assert all(len(row) == 40 for row in lower["rows"])

    # Keep ordinary readable text alongside 40 truly unmatched cells.
    # Multicolor is per-character: only cells with color bit 3 set use it.
    controller.type('PRINT CHR$(142):POKE646,1:PRINT CHR$(147)\n'
                    'PRINT "PARTIAL TEXT"\n'
                    'POKE53282,2:POKE53283,5\n'
                    'POKE53270,PEEK(53270)OR16\n'
                    'FORI=0TO39:POKE1424+I,1:POKE55696+I,11:NEXT\n')
    partial = wait_text(process, controller, lambda rows:
                        "PARTIAL TEXT" in rows and rows[10] == "~" * 40)
    assert sum(row.count("~") for row in partial["screen_text"]["rows"]) >= 40

    controller.type("POKE53270,PEEK(53270)AND239\n"
                    "POKE 53265,11\n")  # Blank via VIC-II DEN.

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
    parser.add_argument("--commentary", action="store_true",
                        help="Also exercise the optional Cairo overlay")
    args = parser.parse_args()
    charset = args.charset
    run(charset.resolve(strict=True) if charset is not None else None,
        commentary=args.commentary)
    print("Pixel text recognition passed: BASIC, Unicode symbols, "
          "both font banks, and partial grids")
