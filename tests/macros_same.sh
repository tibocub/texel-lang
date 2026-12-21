#!/bin/bash
# The compiler written in texel (build/texelc) must expand macros like the Nim one: every program that uses a macro or `comp`
# must print the same and exit the same through both.
cd "$(dirname "$0")/.." || exit 1
./build/texel build -l clang -l ffi selfhost/texelc.texel -o build/texelc > /dev/null 2>&1 || { echo "FAIL: could not build build/texelc"; exit 1; }
fail=0; n=0
for f in $(grep -l '^macro \|comp ' tests/programs/*.texel docs/examples/*.texel); do
  n=$((n + 1))
  a=$(./build/texel run "$f" 2>&1; echo "rc=$?")
  b=$(./build/texelc run "$f" 2>&1; echo "rc=$?")
  # the compile-time program lives in a temp directory with a different name in each compiler
  a=$(echo "$a" | sed -E 's#/[^ :]*/macro_driver.texel#DRIVER#g; s#^texelc?: this is in#texel: this is in#')
  b=$(echo "$b" | sed -E 's#/[^ :]*/macro_driver.texel#DRIVER#g; s#^texelc?: this is in#texel: this is in#')
  if [ "$a" != "$b" ]; then echo "DIFFERENT: $f"; diff <(echo "$a") <(echo "$b") | head -6; fail=1; fi
done
[ $fail = 0 ] && echo "macros same: $n programs, 0 differ"
exit $fail
