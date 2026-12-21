#!/bin/bash
# The printer written in texel (selfhost/printer.texel) must print every parsable texel file of the repository exactly as
# compiler/printer.nim does (`texel print`).
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build selfhost/printdump.texel -o build/printdump > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/printdump.texel"; exit 1; }
n=0
bad=0
for f in docs/examples/*.texel tests/programs/*.texel tests/programs/lib/*.texel std/*.texel selfhost/*.texel tests/parser_errors/valid_*.texel; do
  want=$(./build/texel print "$f" 2>/dev/null) || continue      # files that do not parse are covered by parser_same.sh
  got=$(./build/printdump "$f" 2>&1)
  n=$((n + 1))
  if [ "$want" != "$got" ]; then
    bad=$((bad + 1))
    echo "DIFFERENT: $f"
    diff <(echo "$want") <(echo "$got") | head -6 | cut -c1-200
  fi
done
[ $bad -eq 0 ] && echo "printer same: $n files, 0 differ" || { echo "printer same: $bad differ"; exit 1; }
