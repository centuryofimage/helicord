#!/usr/bin/env sh
# Compile lab/probe with the pinned compiler and dump asm and LLVM IR.
#
#   lab/asm.sh [symbol]
#
# Writes lab/out/probe.s and lab/out/probe.ll. With a symbol, also prints
# that function's asm. Nothing is linked, so no MSVC linker is needed.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/probe"
cargo rustc --release --lib -- --emit=asm,llvm-ir -C "llvm-args=-x86-asm-syntax=intel"
mkdir -p "$here/out"
# Newer cargo puts these under target/release/build/probe/<hash>/out, older
# under target/release/deps, so take the newest match anywhere.
newest() { find "$here/probe/target/release" -name "probe-*.$1" -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-; }
cp "$(newest s)" "$here/out/probe.s"
cp "$(newest ll)" "$here/out/probe.ll"
echo "wrote lab/out/probe.s and lab/out/probe.ll" >&2
if [ $# -ge 1 ]; then
    awk -v sym="$1" '$0 ~ "^"sym":" {p=1} p {print} p && /\.seh_endproc/ {exit}' "$here/out/probe.s"
fi
