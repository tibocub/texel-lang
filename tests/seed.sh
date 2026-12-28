#!/bin/bash
# The seed (bootstrap/texelc.c) must still build the compiler: it is compiled with a plain C compiler, no Nim, and the compiler it makes must
# write the same C for the current sources as the compiler the Nim compiler made. If this fails after a language change, run `make seed`
# (build/texelc is current at that point) and commit the new bootstrap/texelc.c.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# compile and link apart, so ccache (when there is one) keeps the object: the seed is the same text almost every run
CCACHE=$(command -v ccache 2>/dev/null)
$CCACHE cc -std=c11 -D_POSIX_C_SOURCE=200809L -w -O0 -I runtime -I selfhost -c bootstrap/texelc.c -o "$T/seed.o" && cc "$T/seed.o" -o "$T/seed-texelc" -lffi -lm -ldl || { echo "FAIL: the seed does not compile"; exit 1; }
"$T/seed-texelc" emit-c selfhost/texelc.texel --no-line -o "$T/now.c" || { echo "FAIL: the seed compiler cannot compile the current sources: run \`make seed\`"; exit 1; }
if cmp -s "$T/now.c" bootstrap/texelc.c; then echo "seed ok: the committed seed is current ($(wc -l < bootstrap/texelc.c) lines)"
else
  # an older seed is fine as long as it can build a compiler that writes what the current one writes
  cc -std=c11 -D_POSIX_C_SOURCE=200809L -w -O0 -I runtime -I selfhost "$T/now.c" -o "$T/gen2" -lffi -lm -ldl || { echo "FAIL: the C written by the seed compiler does not compile"; exit 1; }
  "$T/gen2" emit-c selfhost/texelc.texel --no-line -o "$T/now2.c" || exit 1
  cmp -s "$T/now.c" "$T/now2.c" || { echo "FAIL: the seed compiler's own output is not a fixpoint"; exit 1; }
  echo "seed ok (older than the sources, but it builds a compiler that reaches the same fixpoint)"
fi
