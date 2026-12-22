#!/bin/bash
# Self-hosting: the compiler written in texel (selfhost/texelc.texel) must compile itself, and the result must be a fixpoint.
#   stage 1: built by the Nim compiler            (build/texelc)
#   stage 2: stage 1 compiles selfhost/texelc.texel   (a C compiler turns its C into a program)
#   stage 3: stage 2 compiles selfhost/texelc.texel again
# The C of stage 2 and stage 3 must be identical, and equal to what the Nim compiler writes for the same source.
# And the programs themselves: the compiler that stage 2 builds (stage 3) must be byte for byte the program stage 2 is, so recompiling
# the compiler with itself never changes it (the C compiler is deterministic and no path or time ends up in the binary).
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build -l ffi selfhost/texelc.texel -o build/texelc > /dev/null 2>&1 || { echo "FAIL: could not build stage 1 (selfhost/texelc.texel)"; exit 1; }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
./build/texelc build -l ffi selfhost/texelc.texel -O 0 -o "$T/stage2" || { echo "FAIL: stage 1 could not build stage 2"; exit 1; }
./build/texelc emit-c selfhost/texelc.texel -o "$T/c1.c" || { echo "FAIL: stage 1 could not emit C"; exit 1; }
"$T/stage2" emit-c selfhost/texelc.texel -o "$T/c2.c" || { echo "FAIL: stage 2 could not emit C"; exit 1; }
./build/texel emit-c selfhost/texelc.texel -o "$T/c0.c"
cmp -s "$T/c1.c" "$T/c2.c" || { echo "FAIL: stage 2 wrote different C than stage 1"; exit 1; }
# equal to the Nim compiler's C, unless the compiler's own source is a listed exception (a bug fixed in selfhost/ only)
grep -q '^selfhost/texelc.texel ' tests/same_exceptions.txt || cmp -s "$T/c0.c" "$T/c2.c" || { echo "FAIL: the texel compiler wrote different C than the Nim compiler"; exit 1; }
"$T/stage2" build -l ffi selfhost/texelc.texel -O 0 -o "$T/stage3" > /dev/null 2>&1 || { echo "FAIL: stage 2 could not build stage 3"; exit 1; }
cmp -s "$T/stage2" "$T/stage3" || { echo "FAIL: the compiler built by stage 2 is not the same program as stage 2"; exit 1; }
echo "bootstrap ok: stage 1 and stage 2 write identical C ($(wc -l < "$T/c2.c") lines), equal to the Nim compiler's unless listed in same_exceptions.txt; stage 2 and stage 3 are the same binary"
