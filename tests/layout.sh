#!/bin/sh
# The interpreter's memory layout (selfhost/layout.texel) must equal what the C compiler makes of the generated structs:
# for every test program, compile the C plus _Static_assert()s of each size and offset. A mismatch is a compile error.
# (-D_POSIX_C_SOURCE: what texelc defines for the C compile on POSIX systems.)
cd "$(dirname "$0")/.."
fail=0; n=0
tmp=$(mktemp -d)
for f in tests/programs/*.texel tests/texelc/*.texel docs/examples/0[1-7]*.texel docs/examples/1*.texel; do
  case "$(basename $f)" in error_*|abort_*) continue;; esac
  fl=$(grep -m1 '^# flags:' $f | sed 's/# flags://')
  ./build/texelc layout-check $fl $f > $tmp/l.c 2>$tmp/err || { echo "FAIL layout: $f did not compile:"; head -3 $tmp/err; fail=1; continue; }
  if ! ${CC:-cc} -std=c11 -D_POSIX_C_SOURCE=200809L -fsyntax-only -I runtime -I "$(dirname $f)" $tmp/l.c 2> $tmp/cc.err; then
    echo "FAIL layout: $f"; grep -E 'layout:|error' $tmp/cc.err | head -4; fail=1
  fi
  n=$((n+1))
done
rm -rf $tmp
[ $fail = 0 ] && echo "layout ok ($n programs)"
exit $fail
