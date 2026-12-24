#!/bin/bash
# The parser written in texel (selfhost/parser.texel) must build the same syntax tree as compiler/parser.nim (kinds, text,
# spans, flags, type parameters) on every texel file of the repository and on the syntax error samples, and report the same errors.
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build selfhost/astdump.texel -o build/astdump > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/astdump.texel"; exit 1; }
n=0
bad=0
for f in docs/examples/*.texel tests/programs/*.texel tests/programs/lib/*.texel std/*.texel selfhost/*.texel tests/lexer_errors/*.texel tests/parser_errors/*.texel; do
  want=$(./build/texel astdump "$f")
  got=$(./build/astdump "$f" 2>&1)
  n=$((n + 1))
  if [ "$want" != "$got" ]; then
    # fixed in selfhost/ only on purpose (the Nim compiler is frozen): listed in tests/same_exceptions.txt
    if grep -q "^$f[[:space:]]" tests/same_exceptions.txt; then continue; fi
    bad=$((bad + 1))
    echo "DIFFERENT: $f"
    diff <(echo "$want") <(echo "$got") | head -4 | cut -c1-300
  fi
done
[ $bad -eq 0 ] && echo "parser same: $n files, 0 differ" || { echo "parser same: $bad differ"; exit 1; }
