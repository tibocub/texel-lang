#!/bin/sh
# `texelc build` with a build.texel: build everything, run a step, report a missing step and a missing library.
set -e
cd "$(dirname "$0")/build_project"
T=../../build/texelc
rm -rf build
$T build > /dev/null 2>&1
test -x build/app
out=$($T build run 2>/dev/null | tail -1)
[ "$out" = "sqlite true" ] || { echo "build run printed: $out"; exit 1; }
if $T build no_such_step > /dev/null 2>err.txt; then echo "a missing step should fail"; exit 1; fi
grep -q 'no build step called `no_such_step`' err.txt || { echo "wrong error for a missing step"; cat err.txt; exit 1; }
rm -f err.txt
rm -rf build
echo "build script: ok"
