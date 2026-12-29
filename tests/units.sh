#!/usr/bin/env bash
# A program built in pieces (`--units`: a header and one C file per module) must be built the way the one-file build builds it, and must be rebuilt a piece at a time:
#  1. the compiler built from its own sources in pieces compiles itself to exactly the C the one-file compiler writes (a large program, every feature);
#  2. editing one module recompiles one unit; adding a function, a lambda or a call to it in another module changes only the units that use it.
# The programs of tests/programs run in pieces too (a configuration of tests/programs.texel), where behavior is checked.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
T=${TEXELC:-$root/build/texelc}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
outer_cache=${TEXEL_CACHE:-}          # the caller's object cache: part 1 builds the compiler exactly as tests/run.sh does, and finds those objects there
export TEXEL_CACHE=$work/cache        # part 2 counts compiled units, so it needs an empty cache of its own
fail=0
note() { echo "units: $*"; }

# ---- 2. the small program of stable_names.sh, built, edited and built again; `--time` says how many units were compiled
source <(sed -n '/^mk() {/,/^}/p' "$root/tests/stable_names.sh")
mk "$work/p"
cd "$work/p" || exit 1
B="$T build --units --time -O 0 main.texel -o app"
compiled() { $B 2>&1 | sed -n 's/^texelc: compiled \([0-9]*\) of .*/\1/p'; }
expect() {   # expect WHAT UNITS
  local got; got=$(compiled); got=${got:-0}
  if [ "$got" != "$2" ]; then note "$1: compiled $got units, expected $2"; fail=1; fi
}
expect "a first build compiles every unit" 5
[ "$(./app)" = "4 29 2" ] || { note "the first build prints '$(./app)'"; fail=1; }
expect "nothing changed" 0
sed -i 's/a \* by$/a * by + 1/' m2.texel
expect "an edit inside one function" 1
[ "$(./app)" = "4 30 2" ] || { note "after the edit it prints '$(./app)', expected 4 30 2"; fail=1; }
printf '\nfn extra(): int\n  return 7\n' >> m1.texel
expect "a new function" 1
printf '\nfn extra2(): int\n  let q = 3\n  let f = fn(z: int) z + q\n  return f(1)\n' >> m1.texel
expect "a new function with a lambda" 1
sed -i 's/return apply(fn(y: int) y \* 2 + s.len, b.v)/return extra2() + apply(fn(y: int) y * 2 + s.len, b.v)/' m2.texel
expect "a call of it in another module" 1
[ "$(./app)" = "4 34 2" ] || { note "after the call is added it prints '$(./app)', expected 4 34 2"; fail=1; }
# types are not in a shared header: a unit has the types it uses and nothing else, so a new class, or a field of a class one module uses, rebuilds that module and `program`
# (where every class's drop function is), not every unit
printf '\nclass Lonely\n  n: int\n  fn get(self): int\n    return self.n\n\nfn use_lonely(): int\n  return Lonely.new(n: 1).get()\n' >> m1.texel
expect "a new class and a function that uses it" 2
python3 -I - <<'PY'
s = open("m2.texel").read().replace("class Box\n  v: int\n", "class Box\n  v: int\n  w: int = 0\n")
open("m2.texel", "w").write(s)
PY
expect "a new field of a class only one module uses" 2
[ "$(./app)" = "4 34 2" ] || { note "after the new field it prints '$(./app)', expected 4 34 2"; fail=1; }
# two programs with a module in common share its object (the cache is by what a unit says, not by where it was built)
mkdir "$work/s1" "$work/s2"
printf 'class Counter\n  n: int = 0\n  fn bump(self): int\n    self.n += 1\n    return self.n\n\nfn twice(c: Counter): int\n  let a = c.bump()\n  return a + c.bump()\n' > "$work/s1/lib.texel"
cp "$work/s1/lib.texel" "$work/s2/"
printf 'import lib\nfn main()\n  print("#{twice(Counter.new())}")\n' > "$work/s1/main.texel"
printf 'import lib\nclass Other\n  x: int\nfn main()\n  let c = Counter.new()\n  print("#{twice(c)} #{c.n} #{Other.new(x: 4).x}")\n' > "$work/s2/main.texel"
cd "$work/s1" && expect "the first of two programs that share a module" 4
cd "$work/s2" && expect "the second one: only its own main and program are new" 2
[ "$(./app)" = "3 2 4" ] || { note "the second program prints '$(./app)', expected 3 2 4"; fail=1; }
cd "$root" || exit 1

# ---- 1. the compiler, built in pieces, writes the C the one-file compiler writes
mkdir -p "$work/self"
if [ -n "$outer_cache" ]; then export TEXEL_CACHE=$outer_cache; else unset TEXEL_CACHE; fi
if ! $T build --units -O 1 -l ffi selfhost/texelc.texel -o "$work/self/texelc" > "$work/build.out" 2>&1; then
  cat "$work/build.out"; note "the compiler did not build in pieces"; exit 1
fi
$T emit-c selfhost/texelc.texel > "$work/one.c" 2>/dev/null
"$work/self/texelc" emit-c selfhost/texelc.texel > "$work/pieces.c" 2>/dev/null
if ! cmp -s "$work/one.c" "$work/pieces.c"; then
  note "the compiler built in pieces writes different C for itself ($(wc -l < "$work/one.c") lines against $(wc -l < "$work/pieces.c"))"; diff "$work/one.c" "$work/pieces.c" | head -5; fail=1
fi
[ $fail = 0 ] && note "built in pieces: the compiler reproduces its own C ($(wc -l < "$work/one.c") lines); edits rebuild only what they touch"
exit $fail
