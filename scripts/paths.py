"""Shared XDG defaults for operator-only native clients and tests."""

import os
from pathlib import Path


def test_arguments():
    """Read-only fixtures for disposable tests, not runtime defaults."""
    root = Path(__file__).resolve().parents[1]
    core = os.environ.get("C64_TEST_CORE",
                          root / "zig-out/lib/c64-host/vice_x64sc_libretro.so")
    charset = os.environ.get("C64_TEST_CHARSET", root /
                            "vendor/vice-libretro/vice/data/C64/"
                            "chargen-901225-01.bin")
    return ["--core", str(core), "--text-charset", str(charset)]


def host_paths():
    def base(name, fallback):
        value = os.environ.get(name, "")
        path = Path(value)
        return path if value and path.is_absolute() else Path.home() / fallback

    state = base("XDG_STATE_HOME", ".local/state") / "c64-resident"
    # Tests may read externally provisioned ROMs; never infer a resident repo.
    system = Path(os.environ.get("C64_TEST_SYSTEM", state / "system"))
    return {"state": state, "socket": state / "host.sock",
            "storage": state / "disks", "system": system}
