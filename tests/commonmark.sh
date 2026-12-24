#!/bin/sh
# The CommonMark spec's examples against std/markdown (see tests/commonmark.texel). The spec file is downloaded once and not kept in the repository.
f=build/commonmark-spec.json
mkdir -p build
if [ ! -f "$f" ]; then
  curl -sS -m 60 -o "$f.part" https://spec.commonmark.org/0.31.2/spec.json && mv "$f.part" "$f" || { rm -f "$f.part"; echo "commonmark: no network and no $f: skipped"; exit 0; }
fi
# compiled with the sanitizers and the leak check, and interpreted: the same 652 results
./build/texelc run -O 0 --sanitize -D TX_LEAKCHECK tests/commonmark.texel | tail -1 || exit 1
./build/texelc run --interp tests/commonmark.texel | tail -1
