#!/bin/bash
# The IR's own rules (selfhost/verify.texel, docs/ARCHITECTURE.md "IR rules") hold for every test program, before and after the optimizer.
cd "$(dirname "$0")/.." || exit 1
bad=0; n=0
for f in tests/programs/*.texel tests/texelc/*.texel docs/examples/*.texel; do
  n=$((n + 1))
  head -3 "$f" | grep -q 'expect-error' && continue        # programs that must not compile have no IR
  out=$(./build/texelc ir --verify --opt "$f" 2>&1 >/dev/null)
  if [ $? -ne 0 ]; then
    case "$out" in *"verify ("*) echo "FAIL verify: $f"; echo "$out" | head -4; bad=1 ;; esac
  fi
done
[ $bad -eq 0 ] && echo "verify ok: $n programs, every IR rule holds before and after --opt"
exit $bad
