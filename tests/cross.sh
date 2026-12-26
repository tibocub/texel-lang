#!/bin/sh
# Every test program on other CPUs and systems, through `zig cc` (opt in, a few minutes: not part of tests/run.sh).
#   run under qemu-user:  aarch64, arm (32 bit), riscv64, powerpc64 and s390x (both big-endian), x86 (32 bit)
#   built only:           macOS and FreeBSD, x86_64 and aarch64 (macOS cannot be run here; FreeBSD: tests/freebsd.sh)
# A program that imports a C header is skipped: the header is read for this machine. Needs `zig` and the qemu-user programs.
cd "$(dirname "$0")/.." || exit 1
command -v zig > /dev/null 2>&1 || { echo "tests/cross.sh needs zig on the PATH"; exit 1; }
TEXEL_CROSS=1 TEXEL_PROGRAMS_ONLY=cross exec bash tests/run.sh --only=program_matrix
