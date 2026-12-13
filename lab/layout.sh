#!/usr/bin/env sh
# Print type layouts (size, alignment, field order and padding) as the pinned
# compiler lays them out. Filter with a pattern:
#
#   lab/layout.sh            # every type in lab/probe
#   lab/layout.sh Location   # types whose name matches
#
# Uses -Zprint-type-sizes, so it needs the nightly in lab/rust-toolchain.toml.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/probe"
touch src/lib.rs  # print-type-sizes only reports on a fresh compile
out=$(cargo rustc --release --lib -- -Zprint-type-sizes 2>&1)
if [ $# -ge 1 ]; then
    printf '%s\n' "$out" | awk -v pat="$1" '/^print-type-size type:/ {p = ($0 ~ pat)} p'
else
    printf '%s\n' "$out" | rg '^print-type-size'
fi
