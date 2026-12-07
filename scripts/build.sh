#!/usr/bin/env bash
# Build everything needed to run the native host.
set -euo pipefail
cd "$(dirname "$0")/.."

printf '\n==> Setting up pinned tools and headers\n'
./scripts/bootstrap.sh

printf '\n==> Building the VICE core\n'
./scripts/build-core.sh

printf '\n==> Building tcpser\n'
./scripts/build-tcpser.sh

printf '\n==> Building the C64 host\n'
./scripts/zig build -Doptimize=ReleaseSafe

printf '\nFrom the repository root, run: ./zig-out/bin/c64-host\n'
