#!/bin/sh
# Build the compiler and run every test suite. Usage: tests/run.sh [--quick] [--only=STEP,STEP...]
# --only runs just the named steps after the builds (names as in the table printed at the end, spaces written as _: program_matrix, golden, bootstrap...).
# No Nim: the compiler is built from the committed seed (bootstrap/texelc.c) with a C compiler, then it builds its own current sources
# (if that fails, the sources use something the seed lacks: `make seed`, see tests/seed.sh).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
# Every step is timed; the table at the end (also printed when a step fails) says where the time went. build/run-times.txt keeps the last run.
TIMES=build/run-times.txt
: > "$TIMES"
T0=$(date +%s)
ONLY=
QUICK=
for a in "$@"; do
  case $a in
    --only=*) ONLY=",$(echo "${a#--only=}" | tr ' ' '_'),";;
    --quick) QUICK=1;;
  esac
done
# arguments for the program matrix: everything except --only
MATRIX_ARGS=
for a in "$@"; do case $a in --only=*) ;; *) MATRIX_ARGS="$MATRIX_ARGS $a";; esac; done
summary() {
  echo
  echo "time per step (seconds), longest first:"
  sort -rn "$TIMES" | awk '{ s = $1; $1 = ""; printf "  %5d  %s\n", s, substr($0, 2) }'
  echo "  total $(( $(date +%s) - T0 ))"
}
trap summary EXIT
# step NAME COMMAND...: runs the command, records how long it took (a failed step is recorded as FAILED and stops the run)
step() {
  name=$1; shift
  if [ -n "$ONLY" ]; then
    case $name in "make seed compiler"|"build compiler from sources"|"build test tools") ;; *)
      case "$ONLY" in *",$(echo "$name" | tr ' ' '_'),"*) ;; *) return 0;; esac;;
    esac
  fi
  s=$(date +%s)
  "$@" || { echo "$(( $(date +%s) - s )) $name FAILED" >> "$TIMES"; exit 1; }
  echo "$(( $(date +%s) - s )) $name" >> "$TIMES"
}
build_self() { ./build/texelc build -l ffi selfhost/texelc.texel -o build/texelc.cur 2>/dev/null || { echo "FAIL: could not build build/texelc from the sources with the compiler from the seed"; return 1; }; mv build/texelc.cur build/texelc; }
build_tools() {
  for t in roundtrip syntax_cases; do ./build/texelc build selfhost/$t.texel -o build/$t || { echo "FAIL: could not build selfhost/$t.texel"; return 1; }; done
  ./build/texelc build tests/programs.texel -o build/programs || { echo "FAIL: could not build tests/programs.texel"; return 1; }
}
roundtrip() {
  ./build/roundtrip docs/examples/*.texel $(ls tests/programs/*.texel tests/texelc/*.texel | grep -v '/error_') tests/programs/lib/*.texel tests/texelc/lib/*.texel std/*.texel selfhost/*.texel > build/roundtrip.out || { grep -v '^ok ' build/roundtrip.out; return 1; }
  tail -1 build/roundtrip.out
}
# the programs are split over one runner per core (the runner is one process that compiles and runs them one after the other)
matrix() {
  JOBS=$(nproc 2>/dev/null || echo 2)
  ls tests/programs/*.texel tests/texelc/*.texel docs/examples/01_basics.texel docs/examples/02_types.texel docs/examples/03_pipes_collections.texel docs/examples/04_memory.texel docs/examples/05_macros.texel docs/examples/06_c_callback.texel docs/examples/07_c_library_and_errors.texel docs/examples/1[0-4]_*.texel \
    | xargs -P "$JOBS" -n 40 ./build/programs $MATRIX_ARGS ${TEXEL_PROGRAMS_ONLY:+--only=$TEXEL_PROGRAMS_ONLY}
}
embedded() {
  for f in std/*.texel; do
    grep -q "std/$(basename $f)\"" selfhost/modules.texel || { echo "std/$(basename $f) is not embedded in selfhost/modules.texel"; return 1; }
  done
}
step "make seed compiler" make -s build/texelc
step "build compiler from sources" build_self
step "build test tools" build_tools
step layering tests/layering.sh
step syntax_cases ./build/syntax_cases
# every file that has to parse must survive print + parse unchanged (the error samples are not in the list)
step roundtrip roundtrip
step "program matrix" matrix
step export tests/export.sh
step repl tests/repl.sh
step debug tests/debug.sh
step layout tests/layout.sh
# the results the Nim compiler agreed with, recorded at the commit tagged nim-last (lexer, parser, printer, module loader, checker, C backend, REPL, debugger)
step golden python3 -I tests/golden.py
step seed tests/seed.sh
step threads tests/threads.sh
step tools tests/tools.sh
step fs_python tests/fs_python.sh
step commonmark tests/commonmark.sh
step latex tests/latex.sh
step man tests/man.sh
step doc_model tests/doc_model.sh
step doctest tests/doctest.sh
step lsp tests/lsp.sh
step verify tests/verify.sh
step compiler_leaks tests/compiler_leaks.sh
[ -n "$QUICK" ] || step scaling tests/scaling.sh
step bootstrap tests/bootstrap.sh
step fuzz_arith python3 tests/fuzz_arith.py 8 1
step sat_reference python3 tests/sat_reference.py
step build_script tests/build_script.sh
# every file in std/ must be embedded in texelc, or `import std/x` cannot find it
step "std embedded" embedded
