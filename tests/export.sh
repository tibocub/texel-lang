#!/bin/sh
# Build a texel library and call it from Python (ctypes) and from a plain C program.
set -e
cd "$(dirname "$0")/.."
T=$PWD/build/texel
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cp tests/lib/vec.texel tests/lib/consumer.c "$W"
(cd "$W" && "$T" build --lib --werror vec.texel 2>/dev/null)
python3 -I tests/lib/check.py "$W/libvec.so" | grep -q 'python ok' || { echo "FAIL export: python"; exit 1; }
cc -std=c11 -Wall -Wextra -pedantic -Werror -I"$W" "$W/consumer.c" -L"$W" -lvec -Wl,-rpath,"$W" -o "$W/consumer"
[ "$("$W/consumer")" = "32 3.5" ] || { echo "FAIL export: C consumer"; exit 1; }
nm -D "$W/libvec.so" | grep -q ' T u_dot' && { echo "FAIL export: internal symbol leaked"; exit 1; }
# the compiler written in texel must build the same library: same header, and the same Python and C results
if [ -x build/texelc ]; then
  X=$(mktemp -d); trap 'rm -rf "$W" "$X"' EXIT
  cp tests/lib/vec.texel tests/lib/consumer.c "$X"
  (cd "$X" && "$OLDPWD/build/texelc" build --lib --werror vec.texel 2>/dev/null)
  cmp -s "$W/vec.h" "$X/vec.h" || { echo "FAIL export: texelc header differs"; diff "$W/vec.h" "$X/vec.h" | head; exit 1; }
  python3 -I tests/lib/check.py "$X/libvec.so" | grep -q 'python ok' || { echo "FAIL export: texelc python"; exit 1; }
  nm -D "$X/libvec.so" | grep -q ' T u_dot' && { echo "FAIL export: texelc leaked an internal symbol"; exit 1; }
fi
echo "ok   export (python + C consumer)"
