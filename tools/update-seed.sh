#!/bin/sh
# Write bootstrap/texelc.c: the C of the texel compiler, made by the compiler in build/texelc (which must be current). --no-line keeps
# `#line` out, so the seed does not change when a source file only moves lines around.
cd "$(dirname "$0")/.." || exit 1
[ -x build/texelc ] || { echo "build/texelc is missing: run `make`, or tests/run.sh, first" >&2; exit 1; }
build/texelc emit-c selfhost/texelc.texel --no-line -o bootstrap/texelc.c || exit 1
echo "wrote bootstrap/texelc.c ($(wc -l < bootstrap/texelc.c) lines)"
