#!/bin/bash
# The txpm building blocks in apps/txpm (each src/*_test.texel prints `# expect:` lines), in every configuration of ./build/programs.
cd "$(dirname "$0")/.." || exit 1
exec ./build/programs apps/txpm/src/*_test.texel
