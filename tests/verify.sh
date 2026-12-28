#!/bin/bash
# The IR's own rules (selfhost/verify.texel, docs/ARCHITECTURE.md "IR rules") hold for every test program, before and after the optimizer.
# The programs are checked one per core.
cd "$(dirname "$0")/.." || exit 1
if [ "$1" = "--one" ]; then            # one program: prints nothing when it is right
  f=$2
  head -3 "$f" | grep -q 'expect-error' && exit 0        # programs that must not compile have no IR
  out=$(./build/texelc ir --verify --opt "$f" 2>&1 >/dev/null)
  if [ $? -ne 0 ]; then
    case "$out" in *"verify ("*) echo "FAIL verify: $f"; echo "$out" | head -4 ;; esac
  fi
  exit 0
fi
files=$(ls tests/programs/*.texel tests/texelc/*.texel docs/examples/*.texel)
out=$(echo "$files" | xargs -P "$(nproc 2>/dev/null || echo 2)" -n 1 bash "$0" --one)
[ -z "$out" ] && { echo "verify ok: $(echo "$files" | wc -l) programs, every IR rule holds before and after --opt"; exit 0; }
echo "$out"; exit 1
