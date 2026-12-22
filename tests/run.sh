#!/bin/sh
# Build the compiler and run every test suite. Usage: tests/run.sh [--quick]
set -e
cd "$(dirname "$0")/.."
mkdir -p build
for t in roundtrip syntax_cases programs; do nim c --hints:off --warnings:off -o:build/$t tests/$t.nim; done
nim c --hints:off --warnings:off -o:build/texel compiler/texel.nim
./build/texel build -l ffi selfhost/texelc.texel -o build/texelc 2>/dev/null || { echo "FAIL: could not build build/texelc"; exit 1; }
tests/layering.sh
./build/syntax_cases
./build/roundtrip docs/examples/*.texel tests/programs/*.texel tests/programs/lib/*.texel std/*.texel | tail -1
./build/programs "$@" tests/programs/*.texel $(ls tests/texelc/*.texel 2>/dev/null) docs/examples/01_basics.texel docs/examples/02_types.texel docs/examples/03_pipes_collections.texel docs/examples/04_memory.texel docs/examples/05_macros.texel docs/examples/06_c_callback.texel docs/examples/07_c_library_and_errors.texel docs/examples/1[0-4]_*.texel
tests/export.sh
tests/repl.sh
tests/debug.sh
tests/layout.sh
tests/lexer_same.sh
tests/parser_same.sh
tests/printer_same.sh
tests/modules_same.sh
tests/check_same.sh
tests/backend_same.sh
tests/layout_same.sh
tests/macros_same.sh
tests/repl_same.sh
tests/debug_same.sh
tests/seed.sh
tests/threads.sh
tests/tools.sh
tests/verify.sh
case " $* " in *" --quick "*) ;; *) tests/scaling.sh ;; esac
tests/bootstrap.sh
python3 tests/fuzz_arith.py 8 1
python3 tests/sat_reference.py
tests/build_script.sh
# every file in std/ must be listed in the compiler, or `import std/x` cannot find it (the frozen Nim compiler lacks async, so the modules
# written with it are only in texelc)
for f in std/*.texel; do
  case "$(basename $f .texel)" in async|time|thread) ;; *)
    grep -q "\"$(basename $f .texel)\"" compiler/modules.nim || { echo "std/$(basename $f) is not listed in compiler/modules.nim"; exit 1; } ;;
  esac
  grep -q "std/$(basename $f)\"" selfhost/modules.texel || { echo "std/$(basename $f) is not embedded in selfhost/modules.texel"; exit 1; }
done
