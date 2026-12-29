#!/bin/bash
# std/yaml against Ruby's YAML (Psych), the YAML most tools use:
#  - generated documents in the supported subset must read exactly as Psych reads them, with every scalar a string;
#  - the same documents corrupted at random must never crash the reader, and must never be accepted when Psych refuses them or read differently
#    (the reader may refuse more than Psych: it is stricter on purpose).
# Needs ruby and python3; says so and passes when they are missing.
cd "$(dirname "$0")/.." || exit 1
command -v ruby > /dev/null && command -v python3 > /dev/null || { echo "yaml: ruby or python3 is missing: comparison with Psych skipped"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export TEXEL_CACHE=${TEXEL_CACHE:-$T/cache}
./build/texelc build --units -O 1 tests/yaml/dump.texel -o "$T/dumpy" > "$T/build.out" 2>&1 || { cat "$T/build.out"; echo "FAIL: could not build tests/yaml/dump.texel"; exit 1; }
fail=0
same=0; for i in $(seq 1 ${YAML_VALID:-150}); do
  python3 tests/yaml/gen.py $i > "$T/d.yaml"
  ruby tests/yaml/dump.rb "$T/d.yaml" > "$T/exp" 2>/dev/null; "$T/dumpy" "$T/d.yaml" > "$T/got" 2>&1
  if cmp -s "$T/exp" "$T/got"; then same=$((same+1)); else echo "FAIL yaml: document $i reads differently from Psych:"; diff "$T/exp" "$T/got" | head -4; cp "$T/d.yaml" build/yaml_fail_$i.yaml 2>/dev/null; fail=1; fi
done
refused=0; accepted=0; for i in $(seq 1 ${YAML_MUTATED:-300}); do
  python3 tests/yaml/gen.py $((i % 200 + 1)) > "$T/base.yaml"; python3 tests/yaml/mut.py "$T/base.yaml" $i > "$T/m.yaml"
  timeout 10 "$T/dumpy" "$T/m.yaml" > "$T/got" 2>&1; rc=$?
  [ $rc -eq 0 ] || { echo "FAIL yaml: the reader exited with $rc on corrupted document $i"; cp "$T/m.yaml" build/yaml_crash_$i.yaml 2>/dev/null; fail=1; continue; }
  if head -1 "$T/got" | grep -q '^ERR '; then refused=$((refused+1)); continue; fi
  ruby tests/yaml/dump.rb "$T/m.yaml" > "$T/exp" 2> "$T/rb.err"
  if [ -s "$T/rb.err" ]; then
    # an empty document is `false` to Psych's `parse` and an empty mapping to us
    grep -q "undefined method 'root' for false" "$T/rb.err" && [ "$(cat "$T/got")" = "M" ] && { accepted=$((accepted+1)); continue; }
    echo "FAIL yaml: corrupted document $i is accepted but Psych refuses it"; cp "$T/m.yaml" build/yaml_accept_$i.yaml 2>/dev/null; fail=1; continue
  fi
  if cmp -s "$T/exp" "$T/got"; then accepted=$((accepted+1)); else echo "FAIL yaml: corrupted document $i is read differently from Psych"; cp "$T/m.yaml" build/yaml_diff_$i.yaml 2>/dev/null; fail=1; fi
done
[ $fail = 0 ] && echo "yaml ok: $same generated documents read as Psych reads them; of ${YAML_MUTATED:-300} corrupted ones $refused refused, $accepted read as Psych reads them"
exit $fail
