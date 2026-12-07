#!/usr/bin/env python3
"""Offline regression checks for mechanical sample provisioning."""

import array
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

FETCH = runpy.run_path(str(Path(__file__).with_name(
    "fetch-mechanical-sounds.py")))
FRAMES = FETCH["FRAMES"]
RATE = FETCH["RATE"]


class SampleBanks(unittest.TestCase):
    def test_float_headroom_and_explicit_attack_boundaries(self):
        samples = array.array("f", [0]) * (8 * FRAMES)
        starts = [i * FRAMES / RATE for i in range(8)]
        for i in range(8):
            # Include a leading attack and an over-full-scale filtered peak.
            samples[i * FRAMES + 50] = 0.6
            samples[i * FRAMES + 100] = 1.2
        source = {
            "down": [0] * 4, "up": [0] * 4,
            "down_starts": starts[:4], "up_starts": starts[4:],
            "levels": (0.18, 0.065),
        }

        pcm = array.array("h", FETCH["sample_bank"](samples, source))
        if sys.byteorder != "little":
            pcm.byteswap()

        self.assertEqual(len(pcm), 8 * FRAMES)
        for i in range(8):
            level = 0.18 if i < 4 else 0.065
            self.assertEqual(pcm[i * FRAMES + 50],
                             round(level * 32767 / 2))
            self.assertEqual(pcm[i * FRAMES + 100], round(level * 32767))
            self.assertEqual(pcm[i * FRAMES], 0)
            self.assertEqual(pcm[(i + 1) * FRAMES - 1], 0)

    def test_contact_pcm16_extraction_is_unchanged(self):
        samples = array.array("h", [i % 6001 - 3000
                                   for i in range(12 * FRAMES)])
        times = [0.01, 0.06, 0.11, 0.16]
        source = {"down": times, "up": times,
                  "levels": (0.10, 0.075)}
        expected = array.array("h")
        for level in source["levels"]:
            for time in times:
                start = round((time - 0.004) * RATE)
                take = samples[start:start + FRAMES]
                gain = level * 32767 / max(1, max(abs(x) for x in take))
                for i, value in enumerate(take):
                    fade = min(1, i / 22, (FRAMES - 1 - i) / 220)
                    expected.append(round(value * gain * fade))
        if sys.byteorder != "little":
            expected.byteswap()

        actual = FETCH["sample_bank"](samples, source)

        self.assertEqual(actual, expected.tobytes())

    def test_existing_or_partial_installations_are_not_overwritten(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bank = root / "keyboard.wav"
            bank.write_bytes(b"preserve installed bank")
            with patch("urllib.request.urlopen") as download:
                with self.assertRaises(FileExistsError):
                    FETCH["provision"](root, "keyboard", {})
                (root / "keyboard-attribution.txt").write_text("credit")
                (root / "keyboard-provenance.json").write_text("{}")
                FETCH["provision"](root, "keyboard", {})

                download.assert_not_called()
                self.assertEqual(bank.read_bytes(), b"preserve installed bank")


if __name__ == "__main__":
    unittest.main()
