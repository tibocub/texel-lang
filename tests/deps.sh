#!/bin/sh
# `.txpm/deps.map`: what `import NAME` means in a project and inside each package. Two versions of one package side by side, each with its own dependency and its
# own module of the same name; privacy of `_` modules; a dependency that is also a local file is refused. The same output compiled, interpreted and jitted.
cd "$(dirname "$0")/.."
T=${TEXELC:-build/texelc}
fail=0
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
here=$(pwd)
bad() { echo "deps: $1"; fail=1; }
want=$(grep '^# expect: ' tests/deps/proj/main.texel | sed 's/^# expect: //')
for mode in "" "--interp"; do
  got=$($T run $mode tests/deps/proj/main.texel 2>&1)
  [ "$got" = "$want" ] || bad "run $mode gave: $got"
done
got=$(cd "$out" && "$here/$T" run "$here/tests/deps/proj/main.texel" 2>&1)
[ "$got" = "$want" ] || bad "run from another folder gave: $got"
got=$($T check tests/deps/proj/private.texel 2>&1)
echo "$got" | grep -q 'is private to package `logger`' || bad "a private module was importable: $got"
got=$($T check tests/deps/conflict/main.texel 2>&1)
echo "$got" | grep -q 'is a dependency and also a file or folder' || bad "no conflict reported: $got"
# built in pieces too: the two modules called `format` must not share a unit name or a C name
$T build --units -O 0 tests/deps/proj/main.texel -o "$out/main" > "$out/log" 2>&1 || bad "--units build failed: $(cat "$out/log")"
got=$("$out/main" 2>&1)
[ "$got" = "$want" ] || bad "the program built in pieces printed: $got"
# TEXEL_DEPS_MAP: a program that lives away from its map (an installed one) is pointed at it; the roots are read relative to the map's folder, and a missing file is an error
mkdir -p "$out/away"; cp tests/deps/proj/main.texel "$out/away/main.texel"
got=$(cd "$out" && TEXEL_DEPS_MAP="$here/tests/deps/proj/.txpm/deps.map" "$here/$T" run "$out/away/main.texel" 2>&1)
[ "$got" = "$want" ] || bad "TEXEL_DEPS_MAP gave: $got"
got=$(cd "$out" && TEXEL_DEPS_MAP="$out/nothing.map" "$here/$T" check "$out/away/main.texel" 2>&1)
echo "$got" | grep -q 'cannot read TEXEL_DEPS_MAP' || bad "a missing TEXEL_DEPS_MAP was not reported: $got"
# a bad map is a clear error
mkdir -p "$out/p/.txpm"; printf 'only one field\n' > "$out/p/.txpm/deps.map"; printf 'fn main()\n  print(1)\n' > "$out/p/main.texel"
got=$($T check "$out/p/main.texel" 2>&1)
echo "$got" | grep -q 'deps.map line 1: expected NAME, ROOT and ENTRY' || bad "a bad deps.map was not explained: $got"
[ $fail = 0 ] && echo "deps ok"
exit $fail
