#!/bin/sh
# `texelc test --doc`: the examples in our own docs pass, and the runner really fails on a wrong, a broken and an impossible example.
cd "$(dirname "$0")/.."
T=${TEXELC:-build/texelc}
fail=0
files="docs/doc_example/geometry.texel $(grep -l '```texel' std/*.texel std/*/*.texel vendor/*.texel | tr '\n' ' ')"
out=$($T test --doc $files 2>&1) || { echo "doctest: the examples of our docs fail:"; echo "$out"; fail=1; }
bad=$($T test --doc tests/doctest/bad.texel 2>&1); rc=$?
[ $rc = 1 ] || { echo "doctest: bad.texel should fail (rc=$rc)"; fail=1; }
for want in "bad.add, example 1: printed something else (compiled)" "want: 4" "got:  3" "bad.add, example 2: failed to run (compiled)" "expected int, found str" "3 examples, 2 failed, 1 not run"; do
  echo "$bad" | grep -qF -- "$want" || { echo "doctest: bad.texel output lacks \"$want\":"; echo "$bad"; fail=1; }
done
echo "$bad" | grep -q 'example 3' && { echo "doctest: the passing example 3 was reported"; fail=1; }
hm=$($T test --doc tests/doctest/hasmain.texel 2>&1); rc=$?
[ $rc = 1 ] && echo "$hm" | grep -qF "has its own \`fn main\`" || { echo "doctest: hasmain.texel should fail with a hint (rc=$rc): $hm"; fail=1; }
$T test tests/doctest/bad.texel 2>&1 | grep -q 'usage: texelc test --doc' || { echo "doctest: texelc test without --doc should print its usage"; fail=1; }
left=$(ls -a tests/doctest std vendor docs/doc_example | grep -c '^\.doctest_')
[ "$left" = 0 ] || { echo "doctest: $left temporary file(s) left behind"; fail=1; }
[ $fail = 0 ] && echo "doctest ok ($(echo $files | wc -w) files)"
exit $fail
