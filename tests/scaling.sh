#!/bin/bash
# No standard-library operation may grow faster than its input (a hidden quadratic): see bench/scaling.py.
# Timings, so it is skipped by `tests/run.sh --quick`, and it needs a quiet machine.
cd "$(dirname "$0")/.." || exit 1
./build/texelc build -O 2 bench/scaling.texel -o build/scaling 2>/dev/null || { echo "FAIL scaling: could not build bench/scaling.texel"; exit 1; }
if python3 bench/scaling.py > build/scaling.out 2>&1; then
  echo "scaling ok: $(grep -c '^[a-z_]* ' build/scaling.out) operations, none faster than 1.5 in the exponent"
else
  echo "FAIL scaling"; cat build/scaling.out; exit 1
fi
