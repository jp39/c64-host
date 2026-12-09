#!/usr/bin/env python3
"""Disposable real-core SID routing and stereo checks (about 80 seconds)."""

from array import array
from contextlib import contextmanager
from io import BytesIO
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import wave

from paths import test_arguments
from controller import Controller


ROOT = Path(__file__).resolve().parents[1]


@contextmanager
def host(root):
    socket = root / "host.sock"
    software = root / "software"
    software.mkdir()
    environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                       SDL_AUDIODRIVER="dummy")
    with (root / "host.log").open("w") as log:
        process = subprocess.Popen([
            str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
            "--socket", str(socket), "--disks", str(software),
            "--storage-disks", str(root / "storage"),
            "--save-dir", str(root / "saves"),
            "--system-dir", str(root / "system"),
            "--output", str(root / "output"),
            "--mute", "--seconds", "180", "--no-keyboard-sound",
            "--no-joystick-sound", "--no-power-sound",
        ], cwd=ROOT, env=environment, stdout=log, stderr=log)
        controller = Controller(socket)
        try:
            deadline = time.monotonic() + 10
            while not socket.exists():
                assert process.poll() is None, "Host exited during startup"
                assert time.monotonic() < deadline, "Host did not listen"
                time.sleep(0.02)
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
            assert code == 0, (root / "host.log").read_text()[-4000:]


def levels(controller):
    # Let analog filters settle, then capture only post-command samples.
    time.sleep(0.4)
    _, _, data = controller.listen(200)
    with wave.open(BytesIO(data), "rb") as sound:
        assert sound.getnchannels() == 2
        assert sound.getsampwidth() == 2
        samples = array("h", sound.readframes(sound.getnframes()))
    if sys.byteorder != "little":
        samples.byteswap()
    result = []
    for channel in (samples[0::2], samples[1::2]):
        mean = sum(channel) / len(channel)
        result.append(math.sqrt(sum((x - mean) ** 2 for x in channel) /
                                len(channel)))
    return result


def expect_audio(controller, left, right):
    actual = levels(controller)
    for level, audible in zip(actual, (left, right)):
        assert (level > 100 if audible else level < 20), actual


def expect_reads(controller, primary, secondary):
    controller.type('PRINT "SIDREAD";PEEK(54300);PEEK(54332)\n')
    rows = controller.screen_text()["screen_text"]["rows"]
    assert any(row.split() == ["SIDREAD", str(primary), str(secondary)]
               for row in rows), rows


def check(controller):
    state = controller.status()
    assert state["sid_mode"] == "mirror"
    assert state["sid2_address"] == 0xd420

    # Initialize both chips through the primary window. Voice 3 provides
    # an audible sawtooth and a readable sustain envelope for read routing.
    controller.type("FOR I=0 TO 24:POKE 54272+I,0:NEXT\n")
    controller.type("POKE54287,16:POKE54292,240:POKE54290,33\n")
    controller.type("POKE54296,15\n")
    expect_audio(controller, True, True)

    # DUAL does not reset or copy state: the existing tone keeps playing.
    controller.set_sid_mode("dual")
    controller.set_sid_mode("dual")
    expect_audio(controller, True, True)

    # Independently silence SID 2's volume and voice-3 gate/envelope.
    controller.type("POKE54328,0:POKE54324,0:POKE54322,32\n")
    time.sleep(0.5)
    expect_audio(controller, True, False)
    expect_reads(controller, 255, 0)

    # MIRROR reads return primary state, but switching alone does not
    # synchronize chips: SID 2 stays silent until subsequent writes.
    controller.set_sid_mode("mirror")
    expect_audio(controller, True, False)
    expect_reads(controller, 255, 255)

    # $D420 aliases drive both chips in MIRROR, not just SID 2.
    controller.type("POKE54324,240:POKE54322,33:POKE54328,15\n")
    expect_audio(controller, True, True)
    controller.type("POKE54328,0\n")
    expect_audio(controller, False, False)

    # Other stock aliases still target SID 1 in DUAL, both in MIRROR.
    controller.type("POKE54360,15\n")
    expect_audio(controller, True, True)
    controller.set_sid_mode("dual")
    controller.type("POKE54360,0\n")
    expect_audio(controller, False, True)

    controller.reset()
    time.sleep(3.2)
    assert controller.status()["sid_mode"] == "dual"

    # Verify hardware routing survived reset too, not just reported state.
    controller.type("FOR I=0 TO 24:POKE 54272+I,0:NEXT\n")
    controller.type("POKE54287,16:POKE54292,240:POKE54290,33\n")
    controller.type("POKE54296,15\n")
    expect_audio(controller, True, False)


def run():
    with tempfile.TemporaryDirectory(prefix="c64-sid-switch-") as temporary:
        root = Path(temporary)
        with host(root) as controller:
            check(controller)
        assert not list((root / "storage").glob("*.d64"))
    print("PASS: MIRROR/DUAL routing, reads, stereo, transitions, reset")


if __name__ == "__main__":
    run()
