#!/bin/bash
# The C backend written in texel (selfhost/backend_c.texel) must write exactly the C that compiler/backend_c.nim writes,
# for every program the texel front end accepts. Programs it does not support yet are counted, not compared.
cd "$(dirname "$0")/.." || exit 1
mkdir -p build
./build/texel build -l clang selfhost/ccdump.texel -o build/ccdump > /dev/null 2>&1 || { echo "FAIL: could not build selfhost/ccdump.texel"; exit 1; }
python3 -I tests/backend_same.py
