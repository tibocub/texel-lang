#!/usr/bin/env bash
# The C that texelc writes must be stable: an edit to one function may change the C of that function, and nothing else. This is what lets a build
# write only the units that changed and recompile only those (txpm/design/incremental.md). Each variant below edits a copy of one small program;
# the C of the variant is compared with the C of the original, and every line that was removed or replaced must lie inside the function(s) named.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
T=${TEXELC:-$root/build/texelc}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mk() {   # mk DIR: the original program
  mkdir -p "$1"
  cat > "$1/m1.texel" <<'X'
fn apply(f: fn(int): int, x: int): int
  return f(x)

fn identity[T](x: T): T
  return x

fn one(): int
  let k = 3
  return apply(fn(y: int) y + k, 1)
X
  cat > "$1/m2.texel" <<'X'
import m1

class Box
  v: int

  fn scaled(self, by: int): int
    let f = fn(a: int) a * by
    return f(self.v)

fn two(): int
  let b = Box.new(v: 5)
  let s = "x"
  return apply(fn(y: int) y * 2 + s.len, b.v) + one() + b.scaled(2) + identity(4)
X
  cat > "$1/main.texel" <<'X'
import m1
import m2

fn main()
  let words = ["a", "b"]
  words.sort_by(fn(p: str, q: str) p < q)
  print("#{one()} #{two()} #{words.len}")
X
}
mk "$work/base"
"$T" emit-c --no-line "$work/base/main.texel" > "$work/base.c" 2>"$work/err" || { cat "$work/err"; echo "stable names: the original does not compile"; exit 1; }
fail=0
# variant NAME ALLOWED: the file `$work/NAME/<file>` was edited by the commands that follow; ALLOWED is the list of functions whose C may change
check() {
  local name=$1 allowed=$2
  "$T" emit-c --no-line "$work/$name/main.texel" > "$work/$name.c" 2>"$work/err" || { cat "$work/err"; echo "stable names: $name does not compile"; fail=1; return; }
  python3 -I - "$work/base.c" "$work/$name.c" "$name" "$allowed" <<'PY' || fail=1
import re, sys, difflib
a, b, name, allowed = sys.argv[1], sys.argv[2], sys.argv[3], [x for x in sys.argv[4].split() if x]
# a line number in a location string ("m1.texel:9") moves with every edit above it in the same file: that rebuilds the file's own unit, as it must
norm = lambda l: re.sub(r'"([A-Za-z0-9_./-]+\.texel):\d+"', r'"\1:L"', l)
A = [norm(l) for l in open(a).read().split('\n')]; B = [norm(l) for l in open(b).read().split('\n')]
def owners(lines):
    own, cur = [], None
    for l in lines:
        m = re.match(r'^[A-Za-z_][^;]*?\b(\w+)\(.*\) \{$', l)
        if m and cur is None: cur = m.group(1)
        own.append(cur or '')
        if l == '}': cur = None
    return own
# what belongs to an allowed function X (`u_two`): itself, its lambdas and the closure helpers made for them
def belongs(text):
    for x in allowed:
        base = x[2:] if x.startswith('u_') else x
        if text == x: return True
        for tok in (x + '(', x + ' ', 'tx_lam_' + base + '_', '_env_' + base + '_'):
            if tok in text: return True
    return False
oa = owners(A)
bad = {}
sm = difflib.SequenceMatcher(None, A, B, autojunk=False)
for tag, i1, i2, j1, j2 in sm.get_opcodes():
    if tag in ('replace', 'delete'):
        for i in range(i1, i2):
            if not (belongs(oa[i]) or belongs(A[i])):
                bad.setdefault(oa[i] or '(outside any function)', []).append(A[i])
if bad:
    print("stable names: %s changed C outside %s:" % (name, allowed or 'any function'))
    for k, v in sorted(bad.items()):
        print("   in %s: %d line(s), e.g. %s" % (k, len(v), v[0][:110]))
    sys.exit(1)
PY
}
v() { rm -rf "$work/$1"; mk "$work/$1"; }

v add_fn_lambda;   cat >> "$work/add_fn_lambda/m1.texel" <<'X'

fn extra(): int
  let q = 9
  return apply(fn(y: int) y - q, 2)
X
check add_fn_lambda ""

v lambda_in_one;   python3 -I - "$work/lambda_in_one/m1.texel" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("  return apply(fn(y: int) y + k, 1)\n", "  let j = 4\n  return apply(fn(y: int) y + k, 1) + apply(fn(z: int) z * j, 2)\n")
open(p, 'w').write(s)
PY
check lambda_in_one "u_one"

v new_class;       cat >> "$work/new_class/m1.texel" <<'X'

class Counter
  n: int

  fn bump(self, by: int): int
    let add = fn(a: int) a + by
    self.n = add(self.n)
    return self.n
X
check new_class ""

v new_generic_use; cat >> "$work/new_generic_use/m1.texel" <<'X'

fn uses_generic(): str
  return identity("text") + identity("more")
X
check new_generic_use ""

v new_fn_type;     cat >> "$work/new_fn_type/m1.texel" <<'X'

fn pick(f: fn(str, int): bool, s: str): bool
  return f(s, 1)

fn use_pick(): bool
  return pick(fn(a: str, b: int) a.len > b, "abc")
X
check new_fn_type ""

v earlier_module;  python3 -I - "$work/earlier_module/m1.texel" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = "fn first_of_all(): int\n  let w = 1\n  let g = fn(a: int) a + w\n  return g(1)\n\n" + s
open(p, 'w').write(s)
PY
check earlier_module ""

v edit_body;       python3 -I - "$work/edit_body/m2.texel" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("  let s = \"x\"\n", "  let s = \"xyz\"\n  let extra = fn(n: int) n + s.len\n  print(\"#{extra(1)}\")\n")
open(p, 'w').write(s)
PY
check edit_body "u_two"

if [ $fail = 0 ]; then echo "stable names: 7 edits change only the function edited"; else exit 1; fi
