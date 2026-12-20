#!/bin/sh
# Build and run the parser tests. Usage: tests/run.sh
set -e
cd "$(dirname "$0")/.."
mkdir -p build
nim c --hints:off --warnings:off -o:build/roundtrip tests/roundtrip.nim
nim c --hints:off --warnings:off -o:build/syntax_cases tests/syntax_cases.nim
./build/syntax_cases
./build/roundtrip docs/examples/*.texel
