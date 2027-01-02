#!/bin/sh
# A map's hashes are keyed by a number picked once per process, so that chosen keys cannot be made to collide: two runs differ.
set -e
cd "$(dirname "$0")/.."
T=$PWD/build/texelc
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
printf 'fn main()\n  print("#{hash("texel")} #{hash(7)}")\n' > "$W/h.texel"
for how in "" --units; do
  (cd "$W" && "$T" build $how h.texel -o h 2>/dev/null)
  a=$("$W/h"); b=$("$W/h")
  for i in 1 2; do
    x=$(echo "$a" | cut -d' ' -f$i); y=$(echo "$b" | cut -d' ' -f$i)
    [ "$x" != "$y" ] || { echo "FAIL hash seed: the same hash in two runs, build $how: $x"; exit 1; }
  done
done
for how in --interp --jit; do
  # --jit needs libtcc, which a fresh checkout does not have
  a=$("$T" run $how "$W/h.texel" 2>/dev/null) || { [ $how = --jit ] && continue; echo "FAIL hash seed: run $how failed"; exit 1; }
  [ "$a" != "$("$T" run $how "$W/h.texel" 2>/dev/null)" ] || { echo "FAIL hash seed: run $how"; exit 1; }
done
echo "ok   hash seed"
