#!/bin/bash
# The interpreter's memory layout (selfhost/layout.texel) must equal what the C compiler makes of the generated structs:
# for every test program, compile the C plus _Static_assert()s of each size and offset. A mismatch is a compile error.
# (-D_POSIX_C_SOURCE: what texelc defines for the C compile on POSIX systems.) The programs are checked one per core.
cd "$(dirname "$0")/.." || exit 1
if [ "$1" = "--one" ]; then            # one program: prints nothing when it is right, `FAIL ...` lines when not
  f=$2
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  fl=$(grep -m1 '^# flags:' $f | sed 's/# flags://')
  ./build/texelc layout-check $fl $f > $tmp/l.c 2>$tmp/err || { echo "FAIL layout: $f did not compile:"; head -3 $tmp/err; exit 0; }
  ${CC:-cc} -std=c11 -D_POSIX_C_SOURCE=200809L -fsyntax-only -I runtime -I "$(dirname $f)" $tmp/l.c 2> $tmp/cc.err || { echo "FAIL layout: $f"; grep -E 'layout:|error' $tmp/cc.err | head -4; }
  exit 0
fi
files=$(ls tests/programs/*.texel tests/texelc/*.texel docs/examples/0[1-7]*.texel docs/examples/1*.texel | grep -v '/error_\|/abort_')
out=$(echo "$files" | xargs -P "$(nproc 2>/dev/null || echo 2)" -n 1 bash "$0" --one)
[ -z "$out" ] && { echo "layout ok ($(echo "$files" | wc -l) programs)"; exit 0; }
echo "$out"; exit 1
