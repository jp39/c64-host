"""Shared XDG defaults for operator-only native clients and tests."""

import os
from pathlib import Path


def host_paths():
    def base(name, fallback):
        value = os.environ.get(name, "")
        path = Path(value)
        return path if value and path.is_absolute() else Path.home() / fallback

    state = base("XDG_STATE_HOME", ".local/state") / "c64-resident"
    root = Path(__file__).resolve().parents[1]
    return {"state": state, "socket": state / "host.sock",
            "storage": state / "disks", "system": root / "assets/system"}
