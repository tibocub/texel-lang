#!/bin/bash
# The runtime's per-thread state (runtime/rt.h under -DTX_THREADS), checked with the C compilers that matter: sanitizers for memory and
# for data races, and mingw under wine for the Windows thread-local-storage callback.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
check() {   # name, command...
  local name=$1; shift
  if "$@" > "$T/out" 2>&1 && grep -q '^ok:' "$T/out"; then echo "threads: $name ok"
  else echo "FAIL threads: $name"; head -12 "$T/out"; fail=1; fi
}
for cc in gcc clang; do
  command -v $cc > /dev/null || continue
  $cc -std=c11 -Wall -Werror -DTX_THREADS -Iruntime -g -O1 -fsanitize=address,undefined tests/rt_threads.c -o "$T/asan" -lpthread 2>&1 | head -5
  check "$cc address+undefined" "$T/asan"
  if $cc -std=c11 -DTX_THREADS -Iruntime -g -O1 -fsanitize=thread tests/rt_threads.c -o "$T/tsan" -lpthread > "$T/tsan.log" 2>&1
  then check "$cc thread sanitizer" "$T/tsan"
  else echo "threads: $cc thread sanitizer skipped (not installed)"; fi
done
if command -v x86_64-w64-mingw32-gcc > /dev/null && command -v wine > /dev/null; then
  x86_64-w64-mingw32-gcc -std=c11 -Wall -Werror -DTX_THREADS -Iruntime -O1 -static tests/rt_threads.c -o "$T/win.exe" 2>&1 | head -5
  WINEDEBUG=-all check "mingw under wine" wine "$T/win.exe"
fi
# TinyCC has no thread-local storage: asking for threads there must be an error, not a crash later
if [ -f build/libtcc.so ]; then
  if build/texel run --jit -D TX_THREADS docs/examples/01_basics.texel 2>&1 | grep -q 'TinyCC (--jit) has none'; then echo "threads: tcc refuses ok"
  else echo "FAIL threads: tcc did not refuse TX_THREADS"; fail=1; fi
fi
exit $fail
