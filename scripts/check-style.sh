#!/usr/bin/env bash
# Check project-owned source only; vendor code and JSON payloads stay intact.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/zig fmt --check build.zig src

# Source is ASCII today. Expand tabs before measuring the 80-column limit.
failed=0
check_width() {
    local file="$1"
    if ! expand -t 8 "$file" | awk -v file="$file" '
        length($0) > 80 {
            printf "%s:%d: %d columns\n", file, NR, length($0)
            failed = 1
        }
        END { exit failed }
    '; then
        failed=1
    fi
}

check_width build.zig
while IFS= read -r -d '' file; do
    check_width "$file"
done < <(find src scripts agent native \
    -name __pycache__ -prune -o -type f \
    \( -name '*.zig' -o -name '*.c' -o -name '*.h' -o -name '*.py' \
    -o -name '*.sh' -o -name '*.ts' -o -name zig \) -print0)

exit "$failed"
