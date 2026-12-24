#!/bin/sh
# The CommonMark spec's examples, and GitHub's examples for tables, task lists and strikethrough, against std/markdown (see tests/commonmark.texel).
# The spec texts are CC BY-SA: they are downloaded once into build/ and not kept in the repository.
mkdir -p build
fetch() {  # fetch URL FILE
  [ -f "$2" ] && return 0
  curl -sS -m 60 -o "$2.part" "$1" && mv "$2.part" "$2" || { rm -f "$2.part"; return 1; }
}
fetch https://spec.commonmark.org/0.31.2/spec.json build/commonmark-spec.json || { echo "commonmark: no network and no build/commonmark-spec.json: skipped"; exit 0; }
fetch https://raw.githubusercontent.com/github/cmark-gfm/master/test/spec.txt build/gfm-spec.txt || { echo "commonmark: no GFM spec: skipped"; exit 0; }
python3 -I tests/gfm_extract.py build/gfm-spec.txt build/gfm-spec.json || exit 1
# compiled with the sanitizers and the leak check, and interpreted: the same results
for f in build/commonmark-spec.json build/gfm-spec.json; do
  ./build/texelc run -O 0 --sanitize -D TX_LEAKCHECK tests/commonmark.texel --file $f | tail -1 || exit 1
  ./build/texelc run --interp tests/commonmark.texel --file $f | tail -1 || exit 1
done
# what std/markdown/md writes reads back as the same document
./build/texelc run tests/commonmark.texel --roundtrip | tail -1 || exit 1
./build/texelc run tests/commonmark.texel --roundtrip --file build/gfm-spec.json | tail -1 || exit 1
# the writers on every example, under the sanitizers and the leak check: they must not crash, read out of bounds or leak (their output is checked by tests/latex.sh, man.sh and the texelc tests)
for f in build/commonmark-spec.json build/gfm-spec.json; do
  for fmt in tex man text; do
    ./build/texelc run -O 0 --sanitize -D TX_LEAKCHECK tests/render_all.texel $f $fmt > /dev/null || { echo "commonmark: writer $fmt failed on $f"; exit 1; }
  done
done
echo "writers: tex man text ran clean on every example"
