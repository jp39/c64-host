# Host resources and mutable state

## Installation prefix

The host resolves its own resources relative to its executable, never the
resident checkout or caller cwd:

| Prefix-relative path | Purpose |
| --- | --- |
| `bin/c64-host` | Native executable |
| `lib/c64-host/` | VICE core, paired SD2IEC library, provenance |
| `libexec/c64-host/tcpser` | Optional owned modem dependency |
| `share/c64-host/system/vice/` | Licensed ROMs and screen charset |
| `share/c64-host/sounds/` | Optional recordings and attribution |

The development prefix is `zig-out/`. Local `assets/system/` and
`assets/sounds/` are provisioned inputs installed by the Zig build;
`./scripts/build-core.sh` writes the core pair under the prefix by default.
Its optional first argument selects a different output directory.
All dependency sources, build products, ROMs, and sounds remain ignored.
Do not distribute them merely because the project source is MIT-licensed.

Explicit `--core`, `--system-dir`, `--text-charset`, `--sound-dir`, and
`--keyboard-sound` options override resource selection. Keep the SD2IEC
library beside the selected VICE core. The resident supplies its software
catalog through `--disks`; standalone use without that flag has no software
catalog. Books and scenario software belong to the resident repository.

## Mutable state

The default state root remains `$XDG_STATE_HOME/c64-resident`, falling back
to `$HOME/.local/state/c64-resident` for absent, empty, or relative XDG
values. This historical name deliberately remains unchanged so extraction
does not migrate or replace existing saved disks.

Defaults include `disks/` for writable slots, `saves/` for auxiliary data,
and `latest/` for standalone output. The resident chooses its own socket
and host log directories and can pass explicit state paths. Never use a
live state root for tests.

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
