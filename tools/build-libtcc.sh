#!/bin/sh
# Build the optional JIT support: a shared libtcc plus TinyCC's headers and runtime, into build/ next to the texel binary.
# Usage: tools/build-libtcc.sh PATH_TO_TINYCC_SOURCE     (any TinyCC "mob" checkout: git clone https://repo.or.cz/tinycc.git)
# TinyCC is LGPL-2.1: texel loads libtcc at run time and never links or embeds it, so it stays an optional, separate file.
set -e
SRC=$1
[ -f "$SRC/libtcc.c" ] || { echo "usage: $0 PATH_TO_TINYCC_SOURCE (a folder that contains libtcc.c; git clone https://repo.or.cz/tinycc.git)" >&2; exit 2; }
OUT="$(cd "$(dirname "$0")/.." && pwd)/build"
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cp -r "$SRC" "$W/tcc"
cd "$W/tcc"
./configure >/dev/null
make -j4 tcc libtcc1.a >/dev/null 2>&1 || make -j4 >/dev/null
cc -shared -fPIC -O1 -DONE_SOURCE=1 -I. -o "$OUT/libtcc.so" libtcc.c -ldl -lm
mkdir -p "$OUT/tcc"
cp -r include "$OUT/tcc/"
cp libtcc1.a runmain.o bt-exe.o bt-log.o bcheck.o "$OUT/tcc/" 2>/dev/null || cp libtcc1.a runmain.o "$OUT/tcc/"
echo "built $OUT/libtcc.so and $OUT/tcc/ (texel finds them next to its binary)"
