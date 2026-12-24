#!/bin/sh
# Build the compiler and run every test suite. Usage: tests/run.sh [--quick]
# No Nim: the compiler is built from the committed seed (bootstrap/texelc.c) with a C compiler, then it builds its own current sources
# (if that fails, the sources use something the seed lacks: `make seed`, see tests/seed.sh).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
make -s build/texelc
./build/texelc build -l ffi selfhost/texelc.texel -o build/texelc.cur 2>/dev/null || { echo "FAIL: could not build build/texelc from the sources with the compiler from the seed"; exit 1; }
mv build/texelc.cur build/texelc
for t in roundtrip syntax_cases; do ./build/texelc build selfhost/$t.texel -o build/$t || { echo "FAIL: could not build selfhost/$t.texel"; exit 1; }; done
./build/texelc build tests/programs.texel -o build/programs || { echo "FAIL: could not build tests/programs.texel"; exit 1; }
tests/layering.sh
./build/syntax_cases
# every file that has to parse must survive print + parse unchanged (the error samples are not in the list)
./build/roundtrip docs/examples/*.texel $(ls tests/programs/*.texel tests/texelc/*.texel | grep -v '/error_') tests/programs/lib/*.texel tests/texelc/lib/*.texel std/*.texel selfhost/*.texel > build/roundtrip.out || { grep -v '^ok ' build/roundtrip.out; exit 1; }
tail -1 build/roundtrip.out
./build/programs "$@" tests/programs/*.texel $(ls tests/texelc/*.texel 2>/dev/null) docs/examples/01_basics.texel docs/examples/02_types.texel docs/examples/03_pipes_collections.texel docs/examples/04_memory.texel docs/examples/05_macros.texel docs/examples/06_c_callback.texel docs/examples/07_c_library_and_errors.texel docs/examples/1[0-4]_*.texel
tests/export.sh
tests/repl.sh
tests/debug.sh
tests/layout.sh
# the results the Nim compiler agreed with, recorded at the commit tagged nim-last (lexer, parser, printer, module loader, checker, C backend, REPL, debugger)
python3 -I tests/golden.py
tests/seed.sh
tests/threads.sh
tests/tools.sh
tests/fs_python.sh
tests/verify.sh
tests/compiler_leaks.sh
case " $* " in *" --quick "*) ;; *) tests/scaling.sh ;; esac
tests/bootstrap.sh
python3 tests/fuzz_arith.py 8 1
python3 tests/sat_reference.py
tests/build_script.sh
# every file in std/ must be embedded in texelc, or `import std/x` cannot find it
for f in std/*.texel; do
  grep -q "std/$(basename $f)\"" selfhost/modules.texel || { echo "std/$(basename $f) is not embedded in selfhost/modules.texel"; exit 1; }
done
