#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the narrow native API without ROMs or a running host."""

import ctypes
from pathlib import Path
import sys


def run(library):
    core = ctypes.CDLL(str(library.resolve()))
    open_card = core.sd2iec_host_open
    open_card.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
    open_card.restype = ctypes.c_int
    step = core.sd2iec_host_step
    step.argtypes = [ctypes.c_uint64, ctypes.c_uint8]
    step.restype = ctypes.c_int
    reset = core.sd2iec_host_reset
    reset.restype = ctypes.c_int
    insert = core.sd2iec_host_insert
    insert.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
    insert.restype = ctypes.c_int
    image = ctypes.create_string_buffer(512)

    # Invalid requests must not consume the one permitted initialization.
    assert open_card(None, 512) == -1
    assert open_card(image, 0) == -1
    assert open_card(image, 511) == -1
    assert open_card(image, 513) == -1
    assert open_card(image, 128 * 1024 * 1024 + 512) == -1

    assert open_card(image, 512) == 0
    assert open_card(image, 512) == -1

    # An unformatted card must still yield, enter idle, and acknowledge ATN.
    assert step(0, 15) == 15
    assert step(1_001_000, 15) == 15
    step(1_002_000, 14)
    assert step(1_004_000, 14) & 2 == 0

    assert insert(None, 512) == -1
    assert insert(image, 513) == -1
    assert insert(image, 512) == 0
    assert step(0, 15) == 15
    assert insert(None, 0) == 0
    assert step(0, 15) == 15
    assert reset() == 0
    assert step(0, 15) == 15
    step(1_002_000, 14)
    # A controller abandoning a transfer cannot demand unbounded catch-up.
    assert step(2_000_000_000, 14) == -1
    assert step(2_000_000_001, 15) == -1
    assert reset() == -1  # Failure is sticky, never a hidden retry.

    print("PASS: native API bounds, reset, ATN and bounded sticky failure")


if __name__ == "__main__":
    run(Path(sys.argv[1]))
