#!/bin/bash
# The REPL written in texel (texelc repl) must behave like the Nim one (texel repl): the same session text gives the same output, errors
# and abort messages included. A session is a text file in tests/repl/, fed on stdin.
here=$(cd "$(dirname "$0")/.." && pwd)
texel=$here/build/texel
texelc=$here/build/texelc
[ -x "$texelc" ] || { echo "repl same: skipped (no build/texelc)"; exit 0; }
n=0; bad=0
for f in "$here"/tests/repl/*.txt; do
  a=$("$texel" repl < "$f" 2>&1); b=$("$texelc" repl < "$f" 2>&1)
  n=$((n+1))
  if [ "$a" != "$b" ]; then
    bad=$((bad+1)); echo "DIFFER: $f"; diff <(echo "$a") <(echo "$b") | head -8
  fi
done
echo "repl same: $n sessions, $bad differ"
[ $bad -eq 0 ]
