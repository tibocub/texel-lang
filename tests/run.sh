#!/bin/sh
# Build the compiler and run every test suite. Usage: tests/run.sh [--quick]
set -e
cd "$(dirname "$0")/.."
mkdir -p build
for t in roundtrip syntax_cases programs; do nim c --hints:off --warnings:off -o:build/$t tests/$t.nim; done
nim c --hints:off --warnings:off -o:build/texel compiler/texel.nim
tests/layering.sh
./build/syntax_cases
./build/roundtrip docs/examples/*.texel tests/programs/*.texel | tail -1
./build/programs "$@" tests/programs/*.texel docs/examples/01_basics.texel docs/examples/06_c_callback.texel docs/examples/07_c_library_and_errors.texel
tests/export.sh
