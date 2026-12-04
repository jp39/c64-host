#!/usr/bin/env bash
# Build the core independently of the Python reference repository.
set -euo pipefail
cd "$(dirname "$0")/.."

revision=9dba3735d988a857a596cabcc0281ad20bcc90e4
source_dir=vendor/vice-libretro
if [[ ! -d "$source_dir/.git" ]]; then
    mkdir -p vendor
    git init "$source_dir"
    git -C "$source_dir" remote add origin \
        https://github.com/libretro/vice-libretro.git
    git -C "$source_dir" fetch --depth 1 origin "$revision"
    git -C "$source_dir" checkout --detach FETCH_HEAD
fi

# Never silently switch an operator's existing source checkout.
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    echo "Unexpected VICE checkout; refusing to overwrite it" >&2
    exit 1
fi

make -C "$source_dir" -j"${JOBS:-4}" EMUTYPE=x64sc

# Binaries and their provenance stay local, outside the committed sources.
mkdir -p assets/cores
cp "$source_dir/vice_x64sc_libretro.so" assets/cores/
printf '%s\n' "$revision" > assets/cores/source-revision.txt
