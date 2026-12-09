#!/usr/bin/env python3
"""Targeted real-core checks using isolated hosts and captured room audio."""

import argparse
import array
from contextlib import contextmanager
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import wave

from paths import test_arguments
from controller import Controller

ROOT = Path(__file__).resolve().parents[1]
SOUNDS = Path(os.environ.get("C64_TEST_SOUNDS",
                            ROOT / "zig-out/share/c64-host/sounds"))


@contextmanager
def host(output, kind, keyboard=None):
    directory = output / kind
    directory.mkdir()
    socket = directory / "host.sock"
    command = [
        str(ROOT / "zig-out/bin/c64-host"), *test_arguments(),
        "--socket", str(socket),
        "--disks", str(directory / "software"),
        "--storage-disks", str(directory / "disks"),
        "--system-dir", str(directory / "system"),
        "--save-dir", str(directory / "saves"),
        "--output", str(directory / "host"), "--seconds", "20",
        "--sound-dir", str(SOUNDS),
    ]
    if kind == "keyboard" and keyboard is not None:
        command.extend(["--keyboard-sound", str(keyboard.resolve(strict=True))])
    for layer in ("keyboard", "joystick", "power"):
        if layer != kind:
            command.append(f"--no-{layer}-sound")
    # Muting speakers must not remove input sounds from capture. The power
    # case uses dummy SDL playback to exercise the bounded shutdown drain.
    if kind != "power":
        command.append("--mute")
    environment = dict(os.environ, SDL_VIDEODRIVER="dummy",
                       SDL_AUDIODRIVER="dummy")
    with (directory / "host.log").open("w") as log:
        process = subprocess.Popen(command, cwd=ROOT, env=environment,
                                   stdout=log, stderr=log)
        controller = Controller(socket)
        try:
            deadline = time.monotonic() + 10
            while not socket.exists():
                assert process.poll() is None, directory / "host.log"
                assert time.monotonic() < deadline
                time.sleep(0.01)
            # The worker is live after core startup; allow enough PCM for
            # the first sample window without waiting for BASIC/typing.
            time.sleep(0.20)
            yield controller
        finally:
            if process.poll() is None:
                process.terminate()
            assert process.wait(timeout=5) == 0, directory / "host.log"
            assert not socket.exists()


def audio(controller, output, name, milliseconds):
    _, _, wav = controller.observe(audio_ms=milliseconds)
    (output / f"{name}.wav").write_bytes(wav)
    with wave.open(io.BytesIO(wav), "rb") as source:
        assert source.getsampwidth() == 2
        samples = array.array("h", source.readframes(source.getnframes()))
    return max(abs(sample) for sample in samples)


def events(output, kind):
    path = output / kind / "host/metrics.json"
    return json.loads(path.read_text())["mechanical_sound_events"]


def main(keyboard=None):
    output = Path(tempfile.mkdtemp(prefix="ready-mechanical-sounds-"))
    for kind in ("keyboard", "joystick", "power"):
        assert (SOUNDS / f"{kind}.wav").is_file(), (
            "Set C64_TEST_SOUNDS to provisioned keyboard/joystick/power WAVs")

    with host(output, "keyboard", keyboard) as c:
        c.keys(down=["a"], duration_ms=1500)
        time.sleep(0.10)
        assert audio(c, output, "key-down", 160) > 1000
        c.keys(down=["a"], duration_ms=1500)
        time.sleep(0.14)
        # The SID can have a low analog-noise floor even at BASIC. Check
        # for absence of another loud impact, not bit-exact digital silence.
        assert audio(c, output, "key-held", 80) < 1000
        c.keys(release_all=True)
        time.sleep(0.09)
        assert audio(c, output, "key-up", 150) > 1000

        # Exercise the resident scheduler, including repeated keys, Shift
        # punctuation, and line boundaries. Inspect actual rendered text,
        # not command completion as a proxy for successful keyboard scans.
        time.sleep(3.2)
        text = '10 PRINT "AA!!??<>"\nRUN\n'
        c.type(text)
        rows = c.screen_text()["screen_text"]["rows"]
        assert '10 PRINT "AA!!??<>"' in [row.rstrip() for row in rows]
        assert "AA!!??<>" in [row.rstrip() for row in rows]
        audio(c, output, "resident-typing", 5000)
    assert events(output, "keyboard") == {
        "keyboard": 2 + len(text) * 2 + 8 * 2,
        "joystick": 0, "power": 0}

    with host(output, "joystick") as c:
        c.joystick(2, ["right", "fire"], duration_ms=1500)
        time.sleep(0.10)
        assert audio(c, output, "joystick-down", 160) > 1000
        c.joystick(2, ["right", "fire"], duration_ms=1500)
        time.sleep(0.14)
        assert audio(c, output, "joystick-held", 80) < 1000
        c.joystick(2, [])
        time.sleep(0.09)
        assert audio(c, output, "joystick-up", 150) > 1000
    assert events(output, "joystick") == {
        "keyboard": 0, "joystick": 4, "power": 0}

    with host(output, "power") as c:
        assert audio(c, output, "power-on", 1000) > 1000
        c.reset()
        time.sleep(0.16)
        assert audio(c, output, "reset-silent", 80) < 1000
    assert events(output, "power") == {
        "keyboard": 0, "joystick": 0, "power": 2}

    with host(output, "disabled") as c:
        c.keys(down=["a"], duration_ms=100)
        c.joystick(2, ["fire"], duration_ms=100)
        time.sleep(0.20)
        assert audio(c, output, "disabled", 500) < 1000
    assert events(output, "disabled") == {
        "keyboard": 0, "joystick": 0, "power": 0}

    print("PASS: recorded mechanical sounds, real edges, quiet holds,")
    print("      muted capture, reset, layer toggles, and power-off drain.")
    print(f"Audition WAVs and logs: {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("keyboard", nargs="?", type=Path,
                        help="Test a keyboard bank in a disposable host")
    main(parser.parse_args().keyboard)
