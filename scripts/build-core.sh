#!/usr/bin/env bash
# Build the pinned VICE core locally for this host.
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

# Apply only the reviewed adapter patches; never force conflicts.
patch_file="$PWD/patches/vice-host-modem.patch"
if git -C "$source_dir" apply --check "$patch_file" 2>/dev/null; then
    git -C "$source_dir" apply "$patch_file"
elif ! git -C "$source_dir" apply --reverse --check "$patch_file"; then
    echo "VICE modem patch conflicts with local changes" >&2
    exit 1
fi

patch_file="$PWD/patches/vice-host-sd2iec.patch"
if git -C "$source_dir" apply --check "$patch_file" 2>/dev/null; then
    git -C "$source_dir" apply "$patch_file"
elif ! git -C "$source_dir" apply --reverse --check "$patch_file"; then
    echo "VICE SD2IEC patch conflicts with local changes" >&2
    exit 1
fi

patch_file="$PWD/patches/vice-host-sid.patch"
if git -C "$source_dir" apply --check "$patch_file" 2>/dev/null; then
    git -C "$source_dir" apply "$patch_file"
elif ! git -C "$source_dir" apply --reverse --check "$patch_file"; then
    echo "VICE SID patch conflicts with local changes" >&2
    exit 1
fi

cp src/vice_sid.c "$source_dir/retrodep/c64-host-sid.c"
bash scripts/build-sd2iec.sh
cp native/sd2iec/vice-adapter.c "$source_dir/retrodep/c64-host-sd2iec.c"
cp src/vice_modem.c "$source_dir/retrodep/c64-host-modem.c"
make -C "$source_dir" -j"${JOBS:-4}" EMUTYPE=x64sc

# Binaries and their provenance stay local, outside the committed sources.
output=${1:-zig-out/lib/c64-host}
mkdir -p "$output"
# Replace the inode, never overwrite code mapped by a running host.
core_file=$(mktemp "$output/.vice-core.XXXXXX")
trap 'rm -f "$core_file"' EXIT
cp "$source_dir/vice_x64sc_libretro.so" "$core_file"
chmod 755 "$core_file"
mv -f "$core_file" "$output/vice_x64sc_libretro.so"
core_file=$(mktemp "$output/.sd2iec.XXXXXX")
cp .tools/sd2iec/sd2iec-host.so "$core_file"
chmod 755 "$core_file"
mv -f "$core_file" "$output/sd2iec-host.so"
cp .tools/sd2iec/sources.sha256 "$output/sd2iec-sources.sha256"
sha256sum patches/vice-host-sd2iec.patch native/sd2iec/vice-adapter.c \
    native/sd2iec/upstream.sha256 >> "$output/sd2iec-sources.sha256"
printf '%s\n' "$revision" > "$output/source-revision.txt"
sha256sum patches/vice-host-modem.patch src/vice_modem.c \
    > "$output/host-modem-sources.sha256"
sha256sum patches/vice-host-sid.patch src/vice_sid.c \
    > "$output/host-sid-sources.sha256"
