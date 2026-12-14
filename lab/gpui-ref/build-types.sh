#!/bin/sh
# Build upstream gpui with Phoenix's rustc and print every type layout to
# out/gpui-types.txt. Run assemble.py first.
set -e
cd "$(dirname "$0")"
# raw-dylib imports (getrandom, windows-*) need GNU dlltool plus the `as` it
# runs. The toolchain's self-contained dlltool comes without `as`, so use
# MSYS2's UCRT64 binutils (pacman -S mingw-w64-ucrt-x86_64-binutils).
MSYS_BIN="${MSYS_BIN:-/c/msys64/ucrt64/bin}"
[ -x "$MSYS_BIN/dlltool.exe" ] || { echo "no dlltool in $MSYS_BIN; set MSYS_BIN" >&2; exit 1; }
export PATH="$MSYS_BIN:$PATH"
mkdir -p out
cargo rustc -p gpui --lib -- -Zprint-type-sizes > out/gpui-types.txt 2> out/build.log || {
    grep -E '^error' -A5 out/build.log | head -40
    exit 1
}
wc -l out/gpui-types.txt
