#!/bin/bash
# The lexer written in texel (selfhost/lexer.texel) must produce the same tokens as compiler/lexer.nim on every
# texel file of the repository and on the error samples in tests/lexer_errors/, compiled and interpreted.
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build selfhost/tokens.texel -o build/tokens > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/tokens.texel"; exit 1; }
n=0
bad=0
for f in docs/examples/*.texel tests/programs/*.texel tests/programs/lib/*.texel std/*.texel selfhost/*.texel tests/lexer_errors/*.texel; do
  want=$(./build/texel tokens "$f")
  got=$(./build/tokens "$f" 2>&1)
  n=$((n + 1))
  if [ "$want" != "$got" ]; then
    bad=$((bad + 1))
    echo "DIFFERENT: $f"
    diff <(echo "$want") <(echo "$got") | head -5
  fi
done
# the interpreter must agree on a few (it is slow)
for f in docs/examples/01_basics.texel tests/lexer_errors/mixed.texel; do
  [ "$(./build/texel tokens "$f")" == "$(./build/texel run --interp selfhost/tokens.texel "$f" 2>&1)" ] || { bad=$((bad + 1)); echo "DIFFERENT (interp): $f"; }
done
[ $bad -eq 0 ] && echo "lexer same: $n files, 0 differ" || { echo "lexer same: $bad differ"; exit 1; }
