#!/bin/bash
# The compiler is the biggest texel program, so it is the first place a leak shows. Build it with the leak check and count what it leaves alive
# (tests/compiler_leaks.txt holds the allowed count per input; more than that fails).
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texelc build --units -l ffi -O 1 -D TX_LEAKCHECK selfhost/texelc.texel -o build/texelc_leak > /dev/null 2>&1 || { echo "FAIL: could not build the compiler with the leak check"; exit 1; }
fail=0
while read -r file allowed; do
  case "$file" in ''|'#'*) continue;; esac
  got=$(./build/texelc_leak ir "$file" 2>&1 >/dev/null | sed -n 's/^texel: leak: \([0-9]*\) object.*/\1/p')
  got=${got:-0}
  if [ "$got" -gt "$allowed" ]; then echo "FAIL: compiling $file leaves $got objects alive (allowed $allowed)"; fail=1
  elif [ "$got" -lt "$allowed" ]; then echo "compiler leaks: $file improved, $got now (was $allowed): lower the number in tests/compiler_leaks.txt"
  fi
done < tests/compiler_leaks.txt
[ $fail = 0 ] && echo "compiler leaks: none above the baseline"
exit $fail
