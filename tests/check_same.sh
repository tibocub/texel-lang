#!/bin/bash
# The checker written in texel (selfhost/check.texel) must lower every program it accepts to exactly the IR that
# compiler/check.nim produces (`texel ir`). Programs it does not support yet are counted, not compared.
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build -l clang selfhost/checkdump.texel -o build/checkdump > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/checkdump.texel"; exit 1; }
python3 -I tests/check_same.py
