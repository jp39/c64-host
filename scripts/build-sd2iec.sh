#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Build the pinned GPLv2-only firmware logic separately from the MIT host.
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir=vendor/sd2iec
archive=.tools/sd2iec-source.tar.gz
sha=3ed91d11a7d157dab08a2634f7fb0beb878993c38a9a1e00d6652a6f567d8263
mkdir -p .tools
if [[ ! -d "$source_dir" ]]; then
    if [[ ! -f "$archive" ]]; then
        curl -fL https://sd2iec.de/sd2iec-current-sources.tar.gz -o "$archive"
    fi
    # The URL is mutable: fail closed if upstream has moved. An operator can
    # supply the evaluated archive here; never accept an unreviewed revision.
    printf '%s  %s\n' "$sha" "$archive" | sha256sum -c -
    temporary=$(mktemp -d vendor/.sd2iec.XXXXXX)
    trap 'rm -rf "$temporary"' EXIT
    tar -xzf "$archive" --strip-components=1 -C "$temporary"
    mv "$temporary" "$source_dir"
fi
bash native/sd2iec/build.sh "$source_dir" .tools/sd2iec
