#!/bin/sh
# Build the compiler and run every test suite. Usage: tests/run.sh [--quick] [--only=STEP,STEP...]
# --only runs just the named steps after the builds (names as in the table printed at the end, spaces written as _: program_matrix, golden, bootstrap...).
# No Nim: the compiler is built from the committed seed (bootstrap/texelc.c) with a C compiler, then it builds its own current sources
# (if that fails, the sources use something the seed lacks: `make seed`, see tests/seed.sh).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
# After the builds the steps run side by side, TEXEL_TEST_JOBS at a time (default: one per core; 1 for one after the other). Each one's
# output is printed when it ends, and a failure does not stop the others. A step runs as `run.sh --child --only=STEP`.
# Every step is timed; the table at the end (also printed when a step fails) says where the time went. build/run-times.txt keeps the last run.
TIMES=build/run-times.txt
T0=$(date +%s)
ONLY=
QUICK=
CHILD=
for a in "$@"; do
  case $a in
    --only=*) ONLY=",$(echo "${a#--only=}" | tr ' ' '_'),";;
    --quick) QUICK=1;;
    --child) CHILD=1;;
  esac
done
# arguments for the program matrix: everything except --only
MATRIX_ARGS=
[ -n "$CHILD" ] || : > "$TIMES"
for a in "$@"; do case $a in --only=*|--child) ;; *) MATRIX_ARGS="$MATRIX_ARGS $a";; esac; done
summary() {
  echo
  echo "time per step: seconds on the clock (steps share the cores, so this grows when others run beside it) and seconds of processor time (what the step costs), longest first:"
  sort -rn "$TIMES" | awk '{ s = $1; c = $2; $1 = ""; $2 = ""; printf "  %5d  %5d  %s\n", s, c, substr($0, 3); cs += c } END { printf "  processor time of all steps: %d\n", cs }'
  echo "  total $(( $(date +%s) - T0 ))"
}
# CPU = the processor seconds (user + system) of everything this shell has run and waited for so far. `times` must run in the shell itself, not in a $( ), which
# is a new shell with nothing run yet.
cpu_mark() { times > "$TIMES.cpu"; CPU=$(awk 'NR == 2 { for (i = 1; i <= 2; i++) { split($i, a, /[ms]/); t += a[1] * 60 + a[2] } printf "%d", t }' "$TIMES.cpu"); }
[ -n "$CHILD" ] || trap summary EXIT
# step NAME COMMAND...: runs the command, records how long it took (a failed step is recorded as FAILED and stops the run)
QUEUE=
step() {
  name=$1; shift
  if [ -n "$CHILD" ]; then
    case $name in "make seed compiler"|"build compiler from sources"|"build test tools") return 0;; esac
  fi
  if [ -n "$ONLY" ]; then
    case $name in "make seed compiler"|"build compiler from sources"|"build test tools") ;; *)
      case "$ONLY" in *",$(echo "$name" | tr ' ' '_'),"*) ;; *) return 0;; esac;;
    esac
  fi
  if [ -z "$CHILD" ]; then
    case $name in "make seed compiler"|"build compiler from sources"|"build test tools"|scaling) ;;
      *) QUEUE="$QUEUE $(echo "$name" | tr ' ' '_')"; return 0;;
    esac
  fi
  s=$(date +%s); cpu_mark; c0=$CPU
  "$@" || { cpu_mark; echo "$(( $(date +%s) - s )) $(( CPU - c0 )) $name FAILED" >> "$TIMES"; exit 1; }
  cpu_mark; echo "$(( $(date +%s) - s )) $(( CPU - c0 )) $name" >> "$TIMES"
}
# gcc takes 1.6 times as long at -O 2 as at -O 1 on the compiler, and the compiler it makes is no faster: -O 1. The test tools run briefly: -O 0.
build_self() { ./build/texelc build --units -O 1 -l ffi selfhost/texelc.texel -o build/texelc.cur 2>/dev/null || { echo "FAIL: could not build build/texelc from the sources with the compiler from the seed"; return 1; }; mv build/texelc.cur build/texelc; }
build_tools() {
  for t in roundtrip syntax_cases; do ./build/texelc build --units -O 0 selfhost/$t.texel -o build/$t || { echo "FAIL: could not build selfhost/$t.texel"; return 1; }; done
  ./build/texelc build --units -O 0 tests/programs.texel -o build/programs || { echo "FAIL: could not build tests/programs.texel"; return 1; }
}
roundtrip() {
  ./build/roundtrip docs/examples/*.texel $(ls tests/programs/*.texel tests/texelc/*.texel | grep -v '/error_') tests/programs/lib/*.texel tests/texelc/lib/*.texel std/*.texel vendor/*.texel selfhost/*.texel > build/roundtrip.out || { grep -v '^ok ' build/roundtrip.out; return 1; }
  tail -1 build/roundtrip.out
}
# the programs are split over one runner per core (the runner is one process that compiles and runs them one after the other)
matrix() {
  JOBS=$(nproc 2>/dev/null || echo 2)
  ls tests/programs/*.texel tests/texelc/*.texel docs/examples/01_basics.texel docs/examples/02_types.texel docs/examples/03_pipes_collections.texel docs/examples/04_memory.texel docs/examples/05_macros.texel docs/examples/06_c_callback.texel docs/examples/07_c_library_and_errors.texel docs/examples/1[0-4]_*.texel \
    | xargs -P "$JOBS" -n 40 ./build/programs $MATRIX_ARGS ${TEXEL_PROGRAMS_ONLY:+--only=$TEXEL_PROGRAMS_ONLY}
}
spec_texts() { tests/commonmark.sh && tests/latex.sh && tests/man.sh; }
embedded() {
  for f in std/*.texel; do
    grep -q "std/$(basename $f)\"" selfhost/modules.texel || { echo "std/$(basename $f) is not embedded in selfhost/modules.texel"; return 1; }
  done
}
step "make seed compiler" make -s build/texelc
step "build compiler from sources" build_self
step "build test tools" build_tools
# longest first, so that a long one does not start last
# the results the Nim compiler agreed with, recorded at the commit tagged nim-last (lexer, parser, printer, module loader, checker, C backend, REPL, debugger)
step golden python3 -I tests/golden.py
step compiler_leaks tests/compiler_leaks.sh
step doctest tests/doctest.sh
step bootstrap tests/bootstrap.sh
step "program matrix" matrix
step layout tests/layout.sh
step threads tests/threads.sh
step seed tests/seed.sh
# latex and man read the spec texts that commonmark downloads
step spec_texts spec_texts
step layering tests/layering.sh
step syntax_cases ./build/syntax_cases
# every file that has to parse must survive print + parse unchanged (the error samples are not in the list)
step roundtrip roundtrip
step export tests/export.sh
step hash_seed tests/hash_seed.sh
step repl tests/repl.sh
step debug tests/debug.sh
step tools tests/tools.sh
step fs_python tests/fs_python.sh
step doc_model tests/doc_model.sh
step lsp tests/lsp.sh
step color tests/color.sh
step deps tests/deps.sh
step txpm_cli tests/txpm_cli.sh
step xxsum tests/xxsum.sh
step stable_names tests/stable_names.sh
step units tests/units.sh
step yaml tests/yaml.sh
step txpm tests/txpm.sh
step verify tests/verify.sh
step fuzz_arith python3 tests/fuzz_arith.py 8 1
step sat_reference python3 tests/sat_reference.py
step build_script tests/build_script.sh
# every file in std/ must be embedded in texelc, or `import std/x` cannot find it
step "std embedded" embedded
if [ -z "$CHILD" ] && [ -n "$QUEUE" ]; then
  mkdir -p build/logs
  printf '%s\n' $QUEUE | TIMES_ARGS="$MATRIX_ARGS" xargs -P "${TEXEL_TEST_JOBS:-$(nproc 2>/dev/null || echo 2)}" -I{} sh -c '
    sh tests/run.sh --child --only="$1" $TIMES_ARGS > "build/logs/$1.log" 2>&1; rc=$?
    echo "== $1$([ $rc = 0 ] || echo " FAILED")"; cat "build/logs/$1.log"; [ $rc = 0 ]' _ {} || FAILED=1
  [ -z "$FAILED" ] || { echo "FAIL: $(grep FAILED "$TIMES" | cut -d" " -f3- | tr "\n" " ")"; exit 1; }
fi
# it measures how long things take, so it runs with nothing beside it
[ -n "$QUICK" ] || step scaling tests/scaling.sh
