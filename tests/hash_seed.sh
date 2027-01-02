#!/bin/sh
# A map's hashes are keyed by a number picked once per process, so that chosen keys cannot be made to collide: two runs differ.
set -e
cd "$(dirname "$0")/.."
T=$PWD/build/texelc
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
printf 'fn main()\n  print("#{hash("texel")} #{hash(7)}")\n' > "$W/h.texel"
(cd "$W" && "$T" build h.texel -o h 2>/dev/null)
a=$("$W/h"); b=$("$W/h")
for i in 1 2; do
  x=$(echo "$a" | cut -d' ' -f$i); y=$(echo "$b" | cut -d' ' -f$i)
  [ "$x" != "$y" ] || { echo "FAIL hash seed: the same hash in two runs: $x"; exit 1; }
done
[ "$("$T" run --interp "$W/h.texel")" != "$("$T" run --interp "$W/h.texel")" ] || { echo "FAIL hash seed: the interpreter"; exit 1; }
echo "ok   hash seed"
