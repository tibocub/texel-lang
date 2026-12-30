#!/bin/bash
# Deeper safety checks than tests/run.sh, for now and then: is the C we generate safe, and does the compiler survive odd input?
# Usage: tools/safety.sh [quick|all|fuzz|rc|cbmc|tsan|valgrind|coverage|afl]...   (default: quick)
#   FUZZ_N=200 FUZZ_SEED=7   random programs to run            AFL_SECONDS=600   how long to fuzz the compiler
# A missing tool skips its step. Results and crashing inputs are left under build/safety/ and build/fuzz/.
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
OUT=$ROOT/build/safety
T=$ROOT/build/texelc
mkdir -p "$OUT"
[ -x "$T" ] || { echo "safety: build/texelc is missing"; exit 1; }
CC=${CC:-gcc}
SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-builtin-malloc -fno-builtin-calloc -fno-builtin-free"
failed=()

have() { command -v "$1" > /dev/null || { echo "  skipped: $1 is not installed"; return 1; }; }

fuzz() {   # random programs that alias and mutate memory: interpreter, -O1, -O3 and --safe must agree
  python3 -I tests/fuzz_programs.py "${FUZZ_N:-30}" "${FUZZ_SEED:-$RANDOM}"
}
rc() {     # reference counting and cycle collector, every case for three objects
  $CC -std=c11 -Iruntime -g -O1 $SAN tests/rc_exhaustive.c -o "$OUT/rc" && "$OUT/rc"
}
cbmc_() {  # proof of the checked arithmetic
  have cbmc || return 0
  local d
  for d in "" -DTX_PORTABLE; do
    timeout 300 cbmc -I runtime $d tests/cbmc_arith.c > "$OUT/cbmc.log" 2>&1 || { grep -E 'FAILURE|rror' "$OUT/cbmc.log" | head; return 1; }
    echo "  ok: arithmetic ${d:-with builtins}"
  done
}
tsan() {   # data races (also part of tests/run.sh)
  bash tests/threads.sh
}
valgrind_() {   # reads of uninitialised memory, which ASan and UBSan do not see
  have valgrind || return 0
  local f n=0 bad=0 want got
  for f in tests/texelc/*.texel; do
    grep -q '^# expect-error' "$f" && continue
    "$T" build "$f" -D TX_NO_SMALL_ALLOC -o "$OUT/vg" > /dev/null 2>&1 || continue
    want=$(sed -n 's/^# expect-exit: *//p' "$f")
    (cd "$OUT" && timeout 120 valgrind -q --error-exitcode=99 --leak-check=no ./vg < /dev/null > /dev/null 2> vg.log)
    got=$?
    n=$((n + 1))
    if [ $got = 99 ]; then echo "  FAIL $f"; head -12 "$OUT/vg.log"; bad=$((bad + 1)); fi
  done
  echo "  $n programs under valgrind, $bad with errors"
  [ $bad = 0 ]
}
# the compiler as C, for the two steps that instrument it
compiler_c() { "$T" emit-c selfhost/texelc.texel -o "$OUT/texelc.c" > "$OUT/emit.log" 2>&1 || { tail -5 "$OUT/emit.log"; return 1; }; }
coverage() {    # which compiler lines no test program reaches
  have gcov || return 0
  compiler_c || return 1
  local d=$OUT/cov f
  rm -rf "$d"; mkdir -p "$d"
  (cd "$d" && $CC -std=gnu11 -O0 --coverage -w -I "$ROOT/runtime" -I "$ROOT/selfhost" -c ../texelc.c -o texelc.o && $CC --coverage texelc.o -o texelc -lm -lffi -ldl -pthread) || return 1
  for f in tests/texelc/*.texel tests/programs/*.texel; do
    "$d/texelc" emit-c "$f" -o "$d/out.c" > /dev/null 2>&1
    timeout 60 "$d/texelc" run --interp "$f" < /dev/null > /dev/null 2>&1
  done
  (cd "$ROOT" && gcov -n -o "$d" "$d/texelc.o" 2> /dev/null) | awk -F"'" '/^File/ {f=$2} /^Lines executed/ && f ~ /\.texel$/ && f !~ /\// {sub("Lines executed:", ""); print $0 "  " f}' | sort -n | tee "$d/summary.txt"
}
afl() {         # odd input must not crash the compiler
  have afl-fuzz && have afl-cc || return 0
  compiler_c || return 1
  local d=$OUT/afl
  mkdir -p "$d/seeds"
  find tests/texelc -name '*.texel' -size -3k -exec cp {} "$d/seeds/" \;
  AFL_QUIET=1 afl-cc -std=gnu11 -O1 -w -I runtime -I selfhost "$OUT/texelc.c" -o "$d/texelc" -lm -lffi -ldl -pthread || return 1
  # a panic inside the compiler (exit 101) is a bug as much as a signal is
  AFL_CRASH_EXITCODE=101 AFL_SKIP_CPUFREQ=1 AFL_I_DONT_CARE_ABOUT_MISSING_CRASHES=1 AFL_NO_UI=1 \
    afl-fuzz -V "${AFL_SECONDS:-120}" -t 5000 -i "$d/seeds" -o "$d/findings" -- "$d/texelc" check @@ > "$d/afl.log" 2>&1 || { tail -15 "$d/afl.log"; return 1; }
  local n
  n=$(find "$d/findings" -path '*crashes*' -name 'id*' | wc -l)
  echo "  $n crashing input(s) in $d/findings"
  [ "$n" = 0 ]
}

[ $# = 0 ] && set -- quick
steps=()
for a in "$@"; do
  case $a in
    quick) steps+=(rc cbmc fuzz) ;;
    all) steps+=(rc cbmc fuzz tsan valgrind coverage afl) ;;
    rc|cbmc|fuzz|tsan|valgrind|coverage|afl) steps+=("$a") ;;
    *) echo "safety: unknown step $a"; exit 2 ;;
  esac
done
for s in "${steps[@]}"; do
  echo "== $s"
  case $s in cbmc) cbmc_ ;; valgrind) valgrind_ ;; *) "$s" ;; esac || failed+=("$s")
done
if [ ${#failed[@]} = 0 ]; then echo "safety: all passed"; else echo "safety: FAILED: ${failed[*]}"; exit 1; fi
