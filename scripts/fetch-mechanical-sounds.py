#!/usr/bin/env python3
"""Provision attributed mechanical impacts; requires standalone ffmpeg."""

import argparse
import array
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.request
import wave

RATE = 44100
FRAMES = 2048
# Operator audition identified Space (pair 0) and approved ordinary pairs
# 1–2. Pair 3 remains an existing ordinary-key take, not a specific key ID.
# Preserve ordering: playback reserves pair 0 for Space. Joystick/power
# are representative switches, not specific Commodore hardware recordings.
SOURCES = {
    "keyboard": {
        "page": "https://freesound.org/people/ooguz/sounds/517432/",
        "preview": "517/517432_9692588-lq.ogg",
        "sha256":
            "e6bd87066e020b251da8533f0f8c61b4a9785d201fa890023832393a30cc9671",
        "credit": '"Commodore 64 keyboard sound" by '
                  '\u00d6zcan O\u011fuz (ooguz)',
        "license": "https://creativecommons.org/licenses/by/4.0/",
        "down": (25.9191, 7.6306349206, 8.1282312925, 45.7061),
        "up": (26.0129, 7.7037414966, 8.2226530612, 45.7800),
        # Preserve the auditioned leading attacks, not just 4 ms pre-peak.
        "down_starts": (25.9151, 7.612, 8.115, 45.7021),
        "up_starts": (26.0089, 7.687, 8.217, 45.7760),
        "levels": (0.18, 0.065),
    },
    "joystick": {
        "page": "https://freesound.org/people/michaelkoehler/sounds/219015/",
        "preview": "219/219015_3564812-lq.ogg",
        "sha256":
            "5823f436951f725ab2cacc96d7ffde6c38a8ad43424c9c826413383955d62fd4",
        "credit": '"Button click microswitch" by michaelkoehler',
        "license": "https://creativecommons.org/licenses/by/4.0/",
        "down": (0.0539,) * 4,
        "up": (0.2175,) * 4,
        "levels": (0.10, 0.075),
    },
    "power": {
        "page": "https://freesound.org/people/Breviceps/sounds/457037/",
        "preview": "457/457037_9159316-lq.ogg",
        "sha256":
            "5be4cff71b8366c43c9c598d22579c7c570a9a343f3893a84382447a3e57abe4",
        "credit": '"Light Switch (on / off)" by Breviceps',
        "license": "https://creativecommons.org/publicdomain/zero/1.0/",
        "down": (0.0499,) * 4,
        "up": (0.3991,) * 4,
        "levels": (0.23, 0.23),
    },
}


def sample_bank(samples, source):
    """Normalize before PCM16 conversion; preserve bounded edit fades."""
    bank = array.array("h")
    groups = zip(("down", "up"), source["levels"])
    for group, level in groups:
        times = source.get(group + "_starts")
        if times is None:
            times = [time - 0.004 for time in source[group]]
        for time in times:
            start = round(time * RATE)
            take = samples[start:start + FRAMES]
            if len(take) != FRAMES:
                raise ValueError("Truncated recording")
            peak = max(abs(value) for value in take)
            if peak == 0:
                raise ValueError("Silent transient")
            gain = level * 32767 / peak
            for i, value in enumerate(take):
                envelope = min(1, i / 22, (FRAMES - 1 - i) / 220)
                bank.append(round(value * gain * envelope))
    if sys.byteorder != "little":
        bank.byteswap()
    return bank.tobytes()


def provision(directory, kind, source):
    destination = directory / f"{kind}.wav"
    credit = directory / f"{kind}-attribution.txt"
    manifest = directory / f"{kind}-provenance.json"
    paths = (destination, credit, manifest)
    if all(path.is_file() and not path.is_symlink() for path in paths):
        print(f"Already installed: {destination}")
        return
    if any(path.exists() or path.is_symlink() for path in paths):
        raise FileExistsError(f"Refusing to overwrite partial assets: {kind}")

    url = "https://cdn.freesound.org/previews/" + source["preview"]
    with tempfile.TemporaryDirectory(prefix="ready-sound-source-") as temp:
        input_path = Path(temp) / "source.ogg"
        with urllib.request.urlopen(url, timeout=30) as response:
            data = response.read(5000001)
        if (len(data) > 5000000 or
                hashlib.sha256(data).hexdigest() != source["sha256"]):
            raise ValueError(f"Recording checksum mismatch: {kind}")
        input_path.write_bytes(data)
        # Keyboard filtering can overshoot full scale. Keep float headroom
        # until after normalization; contact banks keep their PCM16 path.
        floating = kind == "keyboard"
        decoded = subprocess.check_output([
            "ffmpeg", "-v", "error", "-i", str(input_path), "-ac", "1",
            "-ar", str(RATE), "-af", "highpass=f=100,lowpass=f=9000",
            "-f", "f32le" if floating else "s16le", "-",
        ])
        samples = array.array("f" if floating else "h", decoded)
        if sys.byteorder != "little":
            samples.byteswap()
        bank = sample_bank(samples, source)
        directory.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=directory) as staging:
            built = Path(staging) / "sound.wav"
            with wave.open(str(built), "wb") as out:
                out.setnchannels(1)
                out.setsampwidth(2)
                out.setframerate(RATE)
                out.writeframes(bank)
            destination.hardlink_to(built)

    attribution = (
        f"{source['credit']}\nSource: {source['page']}\n"
        f"License: {source['license']}\n"
        "Adapted from the public Ogg preview: isolated transients, filtered,\n"
        "trimmed, faded, level-adjusted, and assembled into a sample bank.\n"
        "Runtime playback varies gain/pitch and mixes with C64 audio.\n"
        "The creator does not endorse this project.\n"
    )
    with credit.open("x", encoding="utf-8") as out:
        out.write(attribution)
    with manifest.open("x", encoding="ascii") as out:
        json.dump({**source, "source_url": url, "sample_rate": RATE,
                   "frames_per_take": FRAMES,
                   "bank_sha256": hashlib.sha256(
                       destination.read_bytes()).hexdigest()}, out, indent=2)
        out.write("\n")
    print(f"Installed {destination}; keep its attribution with the asset.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] /
                        "assets/sounds")
    args = parser.parse_args()
    for kind, source in SOURCES.items():
        provision(args.directory, kind, source)


if __name__ == "__main__":
    main()
