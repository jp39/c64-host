# Provisioned assets and mutable host state

Provisioned resources live under the repository's Git-ignored `assets/`.
Mutable host state lives outside the repository, independently of Pi's
work directory and conversations.

## Default locations

| Location | Contents |
| --- | --- |
| `assets/cores/` | Local native core builds |
| `assets/system/vice/` | Operator-provisioned licensed ROMs |
| `assets/disks/software/` | Direct, always-protected software images |
| `assets/bookshelf/` | Active manual text and optional original PDFs |
| State `disks/` | Lazily created writable storage images |
| State `host.sock` | Host control/capture socket |
| State `hosts/host-*/` | Resident-started host logs, PID, frame, metrics |
| State `saves/` | Core-managed auxiliary save data, not disk saves |
| State `migrations/` | Local migration/recovery records |
| `~/.config/c64-resident/pi/` | Pi config, auth, sessions, and work/ |

The state root defaults to `~/.local/state/c64-resident/`.
An absolute `XDG_STATE_HOME` replaces `~/.local/state`; unset, empty, or
relative values fall back to HOME. Native, TypeScript, and Python entry
points agree. ROMs no longer follow XDG_DATA_HOME: their default system
directory is repository `assets/system/`. Pi retains its separate
XDG_CONFIG_HOME-based profile.

VICE may regenerate `vicerc-dump-C64SC` beside its ROMs. The host does not
read that diagnostic configuration dump on startup. Retained software
download archives/provenance from earlier provisioning remain under
`~/.local/share/c64-resident/downloads/`; they are not active assets.

Without `--output`, the native host writes final output to state `latest/`.
The operator capture client defaults to state `captures/live/`. Tests use
OS temporary directories and disposable software/storage roots. Firmware
tests copy only required installed ROMs into their own system directory.

## Read-only SD cards

Software assets include D64 floppies and IMG FAT card images. Images are
scanned at startup; model listings still contain only ID and label.
Select the matching equipment with `select_drive`, then use `insert_disk`
with its catalog ID. There is no fixed SD-card startup option or model
path argument. Each drive remembers its own inserted/ejected media;
`eject_disk` and the status media ID apply to the selected drive.

Cards are immutable, bounded to 128 MiB, and never formatted by the host.
Only one is copied into memory at a time. Switching equipment preserves
C64 RAM; card insertion and reset return its firmware to the card root.

The locally provisioned SIDPLAY64/1,096-tune card is
`assets/disks/software/SD Cards/Ultimate-SID-Playlist-0.73.img`. Its
adjacent JSON manifest maps short filenames to original archive entries
and hashes. Both are ignored assets, not project-licensed music. See the
[SD2IEC guide](../native/sd2iec/README.md) to reproduce and validate it.

## Storage slots

The model sees six storage IDs even before images exist. Each starts with
`label: null`, not a preset project/category name. Each image filename is
exactly `<disk-id>.d64` in the state storage root. IDs are fixed opaque
identities, not hashes of contents, filenames, or labels. The model uses
IDs rather than host paths or list positions. `list_disks` exposes only
`id` and `label`, not protection status or whether an image exists.

Only those filenames in the storage root are catalogued as writable disks.
Other files are left untouched, not silently imported. Software is scanned
recursively from its separate root and is always read-only, even if a
relative path starts with `storage/` or the model requests readonly:false.

Starting a controllable host creates the storage directory and its `.lock`,
not any images. Listing disks also creates no images. First insertion of a
missing slot formats a 35-track D64 with an empty CBM DOS directory and
664 blocks free, without requiring c1541. This applies even when that first
insertion requests write protection. Further insertions and host restarts
reuse the same saved bytes. Existing malformed/unsafe images cause an error,
never automatic repair, deletion, or replacement.

A complete formatted image is written and synced to an exclusive staging
file, then published without overwriting an existing path. Creation failure
is reported, with no silent retry. A crash can leave a `.creating` file;
inspect it with the host stopped instead of deleting it automatically.
Both software and storage root locks are held until VICE stops.

New disks use the first 16 uppercase hex characters of their catalog ID as
the C64 directory header name, with the next two as the DOS ID. These carry
no category/usage meaning and are independent of any box label. Ordinary
insertion does not rewrite existing volume headers.

### Box labels

`label_disk` accepts a storage `disk_id` and `label`: up to 64 printable
ASCII characters. An empty string clears the box label. Software labels
remain the provisioned filenames and cannot be changed by this tool.

Each sticker is a small sidecar beside its image: `<disk-id>.d64.label`.
Missing/empty sidecars mean no label. Labelling an unused slot creates only
the sidecar, not the D64. Labels persist across runs without changing the
ID, filename, on-disk header, file contents, current insertion, or input.
Sidecars are atomically replaced under the storage lock. A crash can leave
an exclusive `.writing` staging file; inspect it rather than silently
retrying. A directory-sync failure after replacement is reported as an
uncertain mutation, not a definite rollback.

To restore a backup, deliberately stop the host and place the saved image
under the matching neutral filename. Back up images and their sidecars
like user documents. Storage IDs remain stable across creation, labelling,
writes, and root relocation. The storage catalog recognizes its six fixed
ID filenames; other names are not silently assigned or imported.

## Operator overrides

Resident launcher:

```text
--host-state-dir DIR   Host logs, auxiliary saves, default socket/storage
--system-dir DIR       Libretro system data directory (contains vice/)
--socket PATH          Override just the control socket
--disks DIR           Protected software root
--storage-disks DIR   Fixed-slot writable storage root
--manual-dir DIR      Curated bookshelf root
```

Native host accepts `--system-dir`, `--save-dir`, `--disks`,
`--storage-disks`, `--output`, and `--socket`. Automatic state storage slots
are enabled with the socket; an explicit `--storage-disks` also enables them.
These are operator configuration, never model-provided filesystem paths.
Startup attaches to a responsive host unchanged. No fallback socket,
automatic socket deletion, or live reconfiguration is used.

Manual native startup using the resident's default socket:

```bash
host_state="${XDG_STATE_HOME:-$HOME/.local/state}/c64-resident"
mkdir -p "$host_state"
chmod 700 "$host_state"
./zig-out/bin/c64-host --socket "$host_state/host.sock"
```

The older scripted disk scenarios use a separate operator-created fixture,
not the live storage slots. To prepare it, with standalone VICE installed:

```bash
mkdir -p assets/example-disks
# Run only if this disposable image does not already exist:
c1541 -format 'EXAMPLE,01' d64 assets/example-disks/scratch.d64
```

## Local migration and fresh start

The local asset move placed protected software, manuals, and licensed ROMs
under `assets/` with verified unchanged hashes. No user host was running.
At the operator's request, all seven old storage images were backed up to a
temporary ZIP with a SHA-256 manifest, verified, then removed from the active
collection. This includes non-blank saved projects and the example scratch
disk. No fresh active images were pre-created and no old saves were restored.

State `migrations/lazy-storage.json` records that temporary backup's absolute
path and original disk hashes. Temporary storage can be cleaned by the OS;
copy the ZIP somewhere durable if you want to retain these older saves.

Later, eight files from three old storage disks were merged into one active
image. The neutral-identity migration moved it to `disks/disk-06.d64` and
changed only its BAM volume name and DOS ID. Every file and directory sector
was preserved; its box label starts null. The pre-change image is backed up
temporarily, with its path and file checksums recorded in state
`migrations/neutral-storage-identities.json`. A subsequent stopped-host
migration renamed it to its full catalog ID plus `.d64`, without changing
any image bytes or its ID. State `migrations/id-storage-filenames.json`
records the verified backup and rename. The old numbered filename is no
longer active.

Earlier migration manifests and the tiny archive of superseded blank source
images remain in state `migrations/`. They are historical recovery material,
not current catalog manifests or ordinary working copies. Old stopped-host
output in `legacy-captures/` was removed at the operator's request.
