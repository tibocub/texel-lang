# Building the texel compiler without Nim: `make` compiles bootstrap/texelc.c (the compiler written in texel, translated to C by an earlier build
# of itself) with any C11 compiler. It needs libffi and its header (libffi-devel / libffi-dev), the clang-c headers (clang-devel / libclang-dev,
# only to compile; libclang itself is loaded when a program imports a C header), and `-ldl` on old glibc. Then `build/texelc` is the compiler.
CC ?= cc
CFLAGS ?= -O1
# Where a system keeps its headers and libraries when they are not on the default path (Homebrew: CPPFLAGS="-I$(brew --prefix libffi)/include -I$(brew --prefix llvm)/include"
# LDFLAGS="-L$(brew --prefix libffi)/lib"), and the libraries to link (FreeBSD has no libdl: LIBS="-lffi -lm").
CPPFLAGS ?=
LDFLAGS ?=
LIBS ?= -lffi -lm -ldl
# Ubuntu, Debian and FreeBSD keep the clang-c headers under a versioned LLVM folder: take the newest (CPPFLAGS comes first and wins).
LLVM_INC := $(addprefix -I,$(shell ls -d /usr/lib/llvm-*/include /usr/local/llvm*/include 2>/dev/null | sort -V | tail -n 1))
# The seed was generated on Linux. macOS calls one stat field differently, and it and FreeBSD hide what is beyond POSIX unless asked.
OSFLAGS :=
ifeq ($(shell uname -s),Darwin)
OSFLAGS := -D_DARWIN_C_SOURCE -Dst_mtim=st_mtimespec
endif
ifeq ($(shell uname -s),FreeBSD)
OSFLAGS := -D__BSD_VISIBLE=1
endif

all: build/texelc

# With ccache installed the compile and the link run apart (a compile-and-link command is not cached), so a rebuild of an unchanged seed is a cache hit.
CCACHE := $(shell command -v ccache 2>/dev/null)

build/texelc: bootstrap/texelc.c runtime/rt.h selfhost/ffi_shim.h selfhost/tcc_shim.h selfhost/clang_shim.h selfhost/host_shim.h
	mkdir -p build
	$(CCACHE) $(CC) -std=c11 -D_POSIX_C_SOURCE=200809L $(OSFLAGS) -w $(CFLAGS) $(CPPFLAGS) $(LLVM_INC) -I runtime -I selfhost -c bootstrap/texelc.c -o build/texelc.o
	$(CC) build/texelc.o $(LDFLAGS) -o $@ $(LIBS)

# After changing selfhost/ in a way that starts using a feature the current seed lacks, write a new seed with the compiler you just built
# (tests/seed.sh says when it is needed): build/texelc must come from the Nim compiler or the old seed.
seed:
	tools/update-seed.sh

test: build/texelc
	tests/run.sh --quick

.PHONY: all seed test
