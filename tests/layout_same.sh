#!/bin/sh
# The layout checks written by the texel compiler (selfhost/layout.texel) must equal the Nim compiler's, byte for byte (modulo the final
# newline), for every program the texel front end accepts; programs it does not support yet are skipped, as in backend_same.
cd "$(dirname "$0")/.."
fail=0; n=0; skipped=0
tmp=$(mktemp -d)
for f in tests/programs/*.texel docs/examples/0[1-7]*.texel docs/examples/1*.texel; do
  case "$(basename $f)" in error_*|abort_*) continue;; esac
  grep -q "^$f " tests/same_exceptions.txt && continue       # fixed in selfhost/ only: differs from the Nim compiler on purpose
  fl=$(grep -m1 '^# flags:' $f | sed 's/# flags://')
  ./build/texel layout-check $fl $f > $tmp/a.c 2>/dev/null || continue
  if ! ./build/texelc layout-check $fl $f > $tmp/b.c 2> $tmp/err; then
    if grep -q 'not supported by the compiler yet' $tmp/err; then skipped=$((skipped+1)); continue; fi
    echo "FAIL layout same: texelc rejected $f"; head -3 $tmp/err; fail=1; continue
  fi
  if [ "$(cat $tmp/a.c)" != "$(cat $tmp/b.c)" ]; then echo "DIFFERENT layout: $f"; diff $tmp/a.c $tmp/b.c | head -5; fail=1; fi
  n=$((n+1))
done
rm -rf $tmp
[ $fail = 0 ] && echo "layout same: $n programs, 0 differ ($skipped not supported yet)"
exit $fail
