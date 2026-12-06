"""Shared XDG defaults for operator-only native clients and tests."""

import os
from pathlib import Path


def host_paths():
    def base(name, fallback):
        value = os.environ.get(name, "")
        path = Path(value)
        return path if value and path.is_absolute() else Path.home() / fallback

    state = base("XDG_STATE_HOME", ".local/state") / "c64-resident"
    data = base("XDG_DATA_HOME", ".local/share") / "c64-resident"
    return {"state": state, "data": data, "socket": state / "host.sock",
            "system": data / "system"}
