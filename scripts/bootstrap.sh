#!/usr/bin/env bash
# Install local, pinned tools and headers without changing the system PATH.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s):$(uname -m)" != Linux:x86_64 ]]; then
    echo "Linux x86-64 required" >&2
    exit 1
fi

# Verify the official archive before extracting any executable code.
mkdir -p .tools vendor/libretro
zig_version=0.15.2
zig_sha=02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239
zig_dir=".tools/zig-x86_64-linux-$zig_version"
zig_archive="zig-x86_64-linux-$zig_version.tar.xz"
zig_url="https://ziglang.org/download/$zig_version"
if [[ ! -x "$zig_dir/zig" ]]; then
    curl -fL --retry 2 "$zig_url/$zig_archive" -o .tools/zig.tar.xz
    printf '%s  %s\n' "$zig_sha" .tools/zig.tar.xz | sha256sum -c -
    tar -xJf .tools/zig.tar.xz -C .tools
fi
[[ "$("$zig_dir/zig" version)" == "$zig_version" ]]

# Only SDL headers are used at build time. The host loads the installed SDL
# runtime dynamically, so no elevated installation is necessary.
sdl_revision=5d249570393f7a37e037abf22cd6012a4cc56a71
if [[ ! -d vendor/SDL/.git ]]; then
    git init vendor/SDL
    git -C vendor/SDL remote add origin https://github.com/libsdl-org/SDL.git
    git -C vendor/SDL fetch --depth 1 origin "$sdl_revision"
    git -C vendor/SDL checkout --detach FETCH_HEAD
fi
if [[ "$(git -C vendor/SDL rev-parse HEAD)" != "$sdl_revision" ]]; then
    echo "Unexpected SDL checkout; refusing to overwrite it" >&2
    exit 1
fi

# Keep the ABI header paired with the tested core revision.
vice_revision=9dba3735d988a857a596cabcc0281ad20bcc90e4
header=vendor/libretro/libretro.h
header_sha=83b26122cc65d5b1db7f4ddb5b10cc69799dadabb4f6e95c461e83e66d877252
raw_url=https://raw.githubusercontent.com/libretro/vice-libretro
if [[ ! -f "$header" ]]; then
    header_path="$vice_revision/libretro-common/include/libretro.h"
    curl -fL --retry 2 "$raw_url/$header_path" -o "$header"
fi
printf '%s  %s\n' "$header_sha" "$header" | sha256sum -c -

echo "Ready: ./scripts/zig build -Doptimize=ReleaseSafe"
