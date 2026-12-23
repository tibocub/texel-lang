#!/bin/bash
# The module loader written in texel (selfhost/modules.texel) must give every program the same merged, renamed and
# tag-filtered declarations as compiler/modules.nim (`texel expand`). Programs that use macros are skipped: `expand`
# runs them, the texel loader does not.
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build selfhost/modulesdump.texel -o build/modulesdump > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/modulesdump.texel"; exit 1; }
n=0
bad=0
for f in docs/examples/*.texel tests/programs/*.texel selfhost/*.texel std/*.texel; do
  grep -qE '^(macro |import std/ast)' "$f" && continue
  [ "$f" = std/thread.texel ] && continue     # uses the `threads` tag, which the frozen Nim compiler does not know
  [ "$f" = std/gc.texel ] && continue         # uses `rt_call`, which it does not know either
  [ "$f" = std/path.texel ] && continue       # new modules: the frozen Nim compiler does not get them
  [ "$f" = std/fs.texel ] && continue
  want=$(./build/texel expand "$f" 2>/dev/null) || continue
  got=$(./build/modulesdump "$f" 2>&1)
  n=$((n + 1))
  if [ "$want" != "$got" ]; then
    bad=$((bad + 1))
    echo "DIFFERENT: $f"
    diff <(echo "$want") <(echo "$got") | head -6 | cut -c1-200
  fi
done
[ $bad -eq 0 ] && echo "modules same: $n programs, 0 differ" || { echo "modules same: $bad differ"; exit 1; }
