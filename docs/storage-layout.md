# Persistent assets and host runtime state

The host is independent of Pi's working directory and conversations. Its
runtime state belongs in XDG state storage, not the repository or Pi work/.
The defaults below use HOME when the relevant XDG variable is unset, empty,
or relative. Absolute XDG overrides are honored by native, TypeScript, and
Python entry points.

## Default locations

| Location | Contents |
| --- | --- |
| Repository `disks/software/` | Direct, protected software disk images |
| Repository `disks/storage/` | Direct, persistent writable project disks |
| Repository `bookshelf/` | Active manual text and optional original PDFs |
| `~/.local/state/c64-resident/host.sock` | Host control/capture socket |
| `~/.local/state/c64-resident/hosts/host-*/` | Resident-started host logs, PID, final frame, metrics |
| `~/.local/state/c64-resident/saves/` | Core-managed auxiliary save data |
| `~/.local/share/c64-resident/system/vice/` | Operator-provisioned ROMs |
| `~/.local/share/c64-resident/downloads/` | Retained software download archives/provenance |
| `~/.config/c64-resident/pi/` | Pi config, auth, sessions, and isolated work/ |

`XDG_STATE_HOME` replaces `~/.local/state`; `XDG_DATA_HOME` replaces
`~/.local/share`. Pi retains its separate XDG_CONFIG_HOME-based profile.
Disk saves live in the storage images themselves, not the core saves/ dir.
`assets/cores/` remains the ignored local native build artifact location.
VICE may also regenerate `vicerc-dump-C64SC` beside its ROMs; the host does
not read that diagnostic configuration dump on startup.

The native host without `--output` writes final output to the state root's
`latest/`. The operator capture client defaults to `captures/live/` under
that root. Explicit `--output` still permits another operator-selected
location. Tests use disposable OS temporary directories, print their paths
for inspection, and never copy the user's disk collection. Firmware tests
copy only the required installed ROMs into their own system directory.

## Operator overrides

Resident launcher:

```text
--host-state-dir DIR   Host logs and auxiliary save state; socket default
                      also follows this directory
--system-dir DIR       Libretro system data directory (contains vice/)
--socket PATH          Override just the control socket
--disks DIR           Direct disk collection (only storage/ writable)
--manual-dir DIR      Curated bookshelf root
```

Native host:

```text
--system-dir DIR       Libretro system data directory
--save-dir DIR         Core auxiliary save directory
--output DIR           Final frame, metrics, and scenario observations
--socket PATH          Explicitly enable the local server
```

These are trusted operator configuration, not model parameters. Starting a
resident attaches to a responsive host unchanged; startup options do not
reconfigure a running machine. No fallback socket or automatic deletion is
used. Keep the state directory private; socket permissions alone are not
a comprehensive OS sandbox.

For manual native startup using the same default socket as the resident:

```bash
host_state="${XDG_STATE_HOME:-$HOME/.local/state}/c64-resident"
mkdir -p "$host_state"
chmod 700 "$host_state"
./zig-out/bin/c64-host --socket "$host_state/host.sock" --disks disks
```

## Migration and recovery

Stop the host deliberately before moving any live disk, socket, ROM, or
state directory. Do not merge conflicting destination trees or overwrite
existing assets. Record hashes and verify them after moves.

The local migration moved the old repository `state/system/` to data
`system/`, `state/software/` to data `downloads/`, and auxiliary saves and
migration records to XDG state. Stopped-host captures were preserved under
state `legacy-captures/`; disposable test runs were removed. The legacy
example disk is now `disks/storage/Example Scratch.d64`.

The earlier disk migration preserved modified working images as the direct
storage disks. Its manifest and the 1.2 KiB archive of superseded blank
source images are in state `migrations/`. The later `xdg-layout.json` records
all moved file hashes. These are one-time recovery records, not active disk
copies. See [disk policy and migration](live-controls.md#disk-collection-and-persistence).

Moving images changes catalog IDs when relative filenames change. List the
catalog again in an old conversation; never reuse stale IDs or restart a
host merely to recover one. The software filenames and storage images are
now the authoritative collection. Back up storage disks like user documents.
