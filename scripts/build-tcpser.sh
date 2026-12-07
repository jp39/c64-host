#!/usr/bin/env bash
# Build a pinned, project-local modem emulator; never start its listeners.
set -euo pipefail
cd "$(dirname "$0")/.."

revision=fe7feff4862406b277e009d14c219f5d16cf1222
source_dir=vendor/tcpser
output_dir=.tools/tcpser

# Fetch only on first provisioning. Existing checkouts can rebuild offline.
if [[ ! -e "$source_dir" ]]; then
    mkdir -p "$source_dir"
    git init "$source_dir"
    git -C "$source_dir" remote add origin \
        https://github.com/go4retro/tcpser.git
    git -C "$source_dir" fetch --depth 1 origin "$revision"
    git -C "$source_dir" checkout --detach FETCH_HEAD
fi

# Do not replace an operator's checkout or publish modified upstream code
# under the pinned revision. Build products are untracked and allowed.
if [[ ! -d "$source_dir/.git" ]] ||
    [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    echo "Unexpected tcpser checkout; refusing to overwrite it" >&2
    exit 1
fi
changes=$(git -C "$source_dir" status --porcelain --untracked-files=no)
if [[ -n "$changes" ]]; then
    echo "Modified tcpser checkout; refusing to build it" >&2
    exit 1
fi

# This small dependency is rebuilt to avoid reusing stale objects or a
# pre-existing executable. Use the system C toolchain, as for the VICE core.
make -C "$source_dir" -B -j"${JOBS:-4}"

# Publish only after a successful build, retaining the upstream license
# statement beside the executable. No system-wide installation is needed.
mkdir -p "$output_dir"
install -m 755 "$source_dir/tcpser" "$output_dir/tcpser"
cp "$source_dir/README.md" "$output_dir/README.md"
printf '%s\n' "$revision" > "$output_dir/source-revision.txt"

printf 'Built: %s/tcpser\n' "$output_dir"
