#!/usr/bin/env python3
"""Real-core live control, reset, and disk persistence checks (about 60 s)."""

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import uuid
import struct
import zlib

from paths import test_arguments
from capture import RemoteError
from controller import Controller


ROOT = Path(__file__).resolve().parents[1]
READY = None


def screen_rows(data):
    compressed = bytearray()
    offset = 8
    while offset < len(data):
        length = struct.unpack_from(">I", data, offset)[0]
        if data[offset + 4:offset + 8] == b"IDAT":
            compressed.extend(data[offset + 8:offset + 8 + length])
        offset += 12 + length
    raw = zlib.decompress(compressed)
    stride = 384 * 3 + 1
    assert len(raw) == stride * 272
    return [raw[y * stride + 1:(y + 1) * stride] for y in range(272)]


def patch(rows, y, x=32, width=48):
    return b"".join(row[x * 3:(x + width) * 3] for row in rows[y:y + 8])


def wait_ready(c, output, name, timeout=30):
    """Match rendered READY pixels, not emulator text or machine memory."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        metadata, image, _ = c.observe()
        rows = screen_rows(image)
        background = rows[35][32 * 3:33 * 3] * (312)
        # Ignore a cursor-only row at column zero, but not any later text.
        ink = [y for y in range(35, 235, 8) if any(
            row[40 * 3:352 * 3] != background for row in rows[y:y + 8]
        )]
        if ink and patch(rows, ink[-1]) == READY:
            (output / f"{name}.png").write_bytes(image)
            return metadata
        time.sleep(0.1)
    snapshot(c, output, f"{name}-timeout")
    raise AssertionError(f"C64 did not return to READY: {name}")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


@contextmanager
def host(output, collection, name):
    path = output / f"{name}.sock"
    environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                       SDL_AUDIODRIVER="dummy")
    with (output / f"{name}.log").open("w") as log:
        process = subprocess.Popen([
            str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
            "--socket", str(path), "--disks", str(collection / "software"),
            "--storage-disks", str(collection / "storage"),
            "--mute", "--seconds", "120",
            "--save-dir", str(output / "saves"),
            "--system-dir", str(output / "system"),
            "--output", str(output / name),
        ], cwd=ROOT, env=environment, stdout=log, stderr=log)
        controller = Controller(path)
        try:
            deadline = time.monotonic() + 10
            while True:
                assert process.poll() is None, "Host exited during startup"
                assert time.monotonic() < deadline, "Host did not listen"
                try:
                    controller.status()
                    break
                except OSError:
                    time.sleep(0.01)
            time.sleep(3.2)
            yield controller
        finally:
            if process.poll() is None:
                process.terminate()
            try:
                code = process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise
            assert code == 0, f"Host failed: {output / name}"
            assert not path.exists()


def snapshot(controller, output, name, audio_ms=0):
    deadline = time.monotonic() + 3
    while True:
        try:
            metadata, image, sound = controller.observe(audio_ms)
            break
        except RemoteError as error:
            if str(error) not in ("NoVideoFrame", "NoAudioSamples"):
                raise
            assert time.monotonic() < deadline
            time.sleep(0.03)
    (output / f"{name}.png").write_bytes(image)
    (output / f"{name}.json").write_text(json.dumps(metadata, indent=2))
    if sound:
        (output / f"{name}.wav").write_bytes(sound)
    return metadata, image


def reject(controller, op, expected, **parameters):
    try:
        controller.command(op, **parameters)
    except RemoteError as error:
        assert str(error) == expected, str(error)
    else:
        raise AssertionError(f"Accepted invalid {op}")


def run():
    global READY
    output = Path(tempfile.mkdtemp(prefix="c64-live-"))
    collection = output / "disks"
    (collection / "software").mkdir(parents=True)
    storage_id = (
        "dc56061c52ac3f38d99d57938641d8b0e145166442e94cf9982081920a8b67ec")
    source = collection / "storage" / f"{storage_id}.d64"
    software = collection / "software/protected.d64"
    subprocess.run(["c1541", "-format", "LIVE,01", "d64", str(software)],
                   check=True, stdout=subprocess.DEVNULL)
    protected_hash = digest(software)

    with host(output, collection, "first") as c:
        _, boot = snapshot(c, output, "boot")
        READY = patch(screen_rows(boot), 75)
        assert len(set(READY)) > 1, "No visible initial READY template"
        wait_ready(c, output, "initial-ready")
        disks = c.disks()
        assert len(disks) == 7
        assert not list((collection / "storage").glob("*.d64"))
        disk = next(d for d in disks if d["id"] == storage_id)
        assert disk["label"] is None
        protected = next(d for d in disks if
                         d["label"] == "software/protected.d64")
        assert all(set(d) == {"id", "label"} for d in disks)
        disk_id = disk["id"]
        reject(c, "keys", "MissingDuration", down=["a"])
        reject(c, "keys", "ConflictingKeys", down=["a"], up=["a"],
               duration_ms=100)
        reject(c, "joystick", "InvalidPort", port=3, buttons=["fire"],
               duration_ms=100)
        reject(c, "insert_disk", "UnknownDisk", disk_id="../../etc/passwd")
        reject(c, "label_disk", "SoftwareReadOnly",
               disk_id=protected["id"], label="No")
        reject(c, "label_disk", "InvalidDiskLabel",
               disk_id=disk_id, label="bad\nlabel")
        reject(c, "label_disk", "InvalidDiskLabel",
               disk_id=disk_id, label="A" * 65)
        c.label_disk(disk_id, "Live projects")
        assert next(d for d in c.disks() if
                    d["id"] == disk_id)["label"] == "Live projects"
        assert not source.exists(), "A sticker must not create an image"
        c.insert_disk(disk_id)
        original_hash = digest(source)
        c.label_disk(disk_id, "Saved projects")
        assert digest(source) == original_hash
        raw = source.read_bytes()
        header = raw[17 * 21 * 256 + 0x90:17 * 21 * 256 + 0xa0]
        assert header.decode("ascii") == disk_id[:16].upper()
        listing = subprocess.check_output(
            ["c1541", str(source), "-list"], text=True)
        assert "664 blocks free" in listing.lower(), listing
        assert len(list((collection / "storage").glob("*.d64"))) == 1
        assert c.status()["inserted_disk_id"] == disk_id

        # Independent modifiers, cancellation, and reset's idempotent ID.
        c.keys(down=["shift"], duration_ms=2000)
        c.keys(down=["a"], duration_ms=120)
        c.keys(up=["shift"])
        receipt = c.type("A" * 100, wait=False)
        c.wait_applied(receipt["command_id"])
        assert c.status()["typing"]
        c.keys(release_all=True)
        assert not c.status()["typing"]
        token = uuid.uuid4().hex
        c.command("reset", command_id=token)
        epoch = c.status()["epoch"]
        c.command("reset", command_id=token)
        assert c.status()["epoch"] == epoch
        time.sleep(2)
        wait_ready(c, output, "reset-ready")

        # Read joysticks through the C64 keyboard/screen, never a debugger.
        c.type("10 PRINT PEEK(56320)AND31;PEEK(56321)AND31\n"
               "20 GOTO 10\nRUN\n")
        c.joystick(2, ["right", "fire"], duration_ms=1000)
        c.joystick(1, ["left"], duration_ms=1000)
        time.sleep(0.15)
        held, image = snapshot(c, output, "joysticks-held")
        time.sleep(1.2)
        released, neutral = snapshot(c, output, "joysticks-released")
        assert held["image"]["sequence"] < released["image"]["sequence"]
        assert image != neutral

        # A disconnected sender still has a finite hold; no connection owns
        # the timing. A new reset cancels any current input and running BASIC.
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.connect(str(c.socket_path))
            connection.sendall(json.dumps({
                "id": 80, "op": "keys", "command_id": uuid.uuid4().hex,
                "down": ["a"], "duration_ms": 120,
            }).encode() + b"\n")
        time.sleep(0.25)
        c.reset()
        assert c.status()["inserted_disk_id"] == disk_id
        fresh, _ = snapshot(c, output, "reset-early", audio_ms=5000)
        assert fresh["epoch"] == epoch + 1
        assert fresh["audio"]["frames"] < 5 * 48000
        time.sleep(2)
        wait_ready(c, output, "before-save")
        c.type('10 PRINT "LIVE DISK"\nSAVE "HELLO",8\n')
        wait_ready(c, output, "saved")
        saved_rows = screen_rows((output / "saved.png").read_bytes())
        expected = patch(saved_rows, 83, x=112, width=72)
        assert len(set(expected)) > 1
        assert digest(source) != original_hash
        c.eject_disk()
        c.reset()
        time.sleep(2)
        assert c.status()["inserted_disk_id"] is None
        wait_ready(c, output, "ejected-ready")
        c.type('LOAD "HELLO",8\n')
        wait_ready(c, output, "reset-ejected")

    saved_hash = digest(source)
    with host(output, collection, "second") as c:
        assert next(d for d in c.disks() if
                    d["id"] == disk_id)["label"] == "Saved projects"
        c.label_disk(disk_id, "")
        assert next(d for d in c.disks() if d["id"] == disk_id)["label"] is None
        assert digest(source) == saved_hash
        wait_ready(c, output, "restarted-ready")
        c.insert_disk(disk_id)
        c.type('LOAD "HELLO",8\n')
        wait_ready(c, output, "loaded")
        c.type("RUN\n")
        wait_ready(c, output, "persisted")
        rows = screen_rows((output / "persisted.png").read_bytes())
        assert any(patch(rows, y, width=72) == expected
                   for y in range(35, 235, 8)), "No rendered LIVE DISK output"
        c.insert_disk(disk_id, readonly=True)
        before = digest(source)
        c.type('SAVE "BLOCK",8\n')
        wait_ready(c, output, "write-rejected")
        c.type('10 OPEN 1,8,15:INPUT#1,A,B$,C,D:PRINT A;B$:CLOSE 1\nRUN\n')
        wait_ready(c, output, "protected")
        c.eject_disk()
        assert digest(source) == before == saved_hash

        # Software must be protected even when the client explicitly asks
        # for writes. The fixture file is OS-writable to test host policy.
        c.insert_disk(protected["id"], readonly=False)
        c.type('SAVE "FORBIDDEN",8\n')
        wait_ready(c, output, "software-write-rejected")
        c.reset()
        time.sleep(2)
        wait_ready(c, output, "software-reset")
        c.type('SAVE "STILLBLOCKED",8\n')
        wait_ready(c, output, "software-still-protected")
        c.eject_disk()
        assert digest(software) == protected_hash

    print(f"PASS: live controls, reset, persistence, protection; {output}")


if __name__ == "__main__":
    run()
