#!/bin/sh
# Build a texel library and call it from Python (ctypes) and from a plain C program, the latter also from several threads.
set -e
cd "$(dirname "$0")/.."
T=$PWD/build/texelc
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cp tests/lib/vec.texel tests/lib/consumer.c "$W"
(cd "$W" && "$T" build --lib --werror vec.texel 2>/dev/null)
python3 -I tests/lib/check.py "$W/libvec.so" | grep -q 'python ok' || { echo "FAIL export: python"; exit 1; }
cc -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -pedantic -Werror -pthread -I"$W" "$W/consumer.c" -L"$W" -lvec -Wl,-rpath,"$W" -o "$W/consumer"
[ "$("$W/consumer")" = "32 3.5" ] || { echo "FAIL export: C consumer"; exit 1; }
nm -D "$W/libvec.so" | grep -q ' T u_dot' && { echo "FAIL export: internal symbol leaked"; exit 1; }
# a host may unload the library while a thread that called it is still alive: ending that thread must not crash
cp tests/lib/unload.c "$W"
cc -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -pthread "$W/unload.c" -o "$W/unload" -ldl
"$W/unload" "$W/libvec.so" || { echo "FAIL export: unloading the library"; exit 1; }
# the header it writes is the one the C consumer includes (vec.h): check it declares the exported functions
grep -q 'vec_dot\|dot' "$W/vec.h" || { echo "FAIL export: the header does not declare the library's functions"; exit 1; }
echo "ok   export (python + C consumer)"
