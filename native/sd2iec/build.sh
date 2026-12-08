#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Compile the native library; installation is owned by build-core.sh.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source_dir=$(realpath "${1:?usage: build.sh SOURCE_ROOT OUTPUT_DIR}")
output=$(realpath -m "${2:?missing output directory}")
mkdir -p "$output"
# Pin all reused modules and headers, not the mutable download URL.
(cd "$source_dir" && sha256sum --quiet -c "$here/upstream.sha256")
# The upstream ARM progmem wrappers are native-safe. Preserve their notices.
cp "$source_dir/src/lpc17xx/"{progmem.h,arch-timer.h,crc.h} "$output/"
cp "$source_dir/src/lpc17xx/llfl-common.h" "$output/"
# JiffyDOS protocol code is reused unchanged; only the hardware layer differs.
# Its unused bitband include contains ARM helpers, so override it locally.
printf '/* No bitband operations in llfl-jiffydos.c. */\n' \
    > "$output/bitband.h"
sources=(buffers fatops fileops errormsg doscmd ff d64ops diskchange
         parser utils led iec fastloader)
inputs=("$here/host.c")
for name in "${sources[@]}"; do
    inputs+=("$source_dir/src/$name.c")
done
# Compile a copy so quoted includes select our hardware headers first.
cp "$source_dir/src/lpc17xx/llfl-jiffydos.c" "$output/"
inputs+=("$output/llfl-jiffydos.c")
cc -std=gnu11 -O2 -g -fPIC -fvisibility=hidden -shared \
    -Werror=implicit-function-declaration -Wl,-z,defs \
    -I"$here" -I"$output" -I"$source_dir/src" \
    "${inputs[@]}" -o "$output/sd2iec-host.so"
sha256sum "${inputs[@]}" "$here/"*.h > "$output/sources.sha256"
