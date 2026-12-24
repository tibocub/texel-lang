# Building the texel compiler without Nim: `make` compiles bootstrap/texelc.c (the compiler written in texel, translated to C by an earlier build
# of itself) with any C11 compiler. It needs libffi and its header (libffi-devel / libffi-dev), the clang-c headers (clang-devel / libclang-dev,
# only to compile; libclang itself is loaded when a program imports a C header), and `-ldl` on old glibc. Then `build/texelc` is the compiler.
CC ?= cc
CFLAGS ?= -O1

all: build/texelc

build/texelc: bootstrap/texelc.c runtime/rt.h selfhost/ffi_shim.h selfhost/tcc_shim.h selfhost/clang_shim.h selfhost/host_shim.h
	mkdir -p build
	$(CC) -std=c11 -D_POSIX_C_SOURCE=200809L -w $(CFLAGS) -I runtime -I selfhost bootstrap/texelc.c -o $@ -lffi -lm -ldl

# After changing selfhost/ in a way that starts using a feature the current seed lacks, write a new seed with the compiler you just built
# (tests/seed.sh says when it is needed): build/texelc must come from the Nim compiler or the old seed.
seed:
	tools/update-seed.sh

test: build/texelc
	tests/run.sh --quick

.PHONY: all seed test
