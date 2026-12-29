#!/bin/bash
# The tools that say where the time goes: `--stats` (counters; with --interp a per-function profile), `prof` (perf), `--time` (compiler phases).
# They are diagnostics, so the checks look at what they must show, not at exact timings.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
TEXELC=${TEXELC:-build/texelc}
ok()  { echo "tools: $1 ok"; }
bad() { echo "FAIL tools: $1"; head -12 "$T/out"; fail=1; }
cat > "$T/p.texel" <<'TX'
class Box
  v: int

fn make(n: int): Box
  return Box.new(v: n)

fn main()
  var t = 0
  for i in 0..100
    let b = make(i)
    t += b.v
  print("#{t}")
TX
# compiled: 100 boxes made and freed, and the sum is right
$TEXELC run --stats "$T/p.texel" > "$T/out" 2>&1
if grep -q '^4950$' "$T/out" && grep -q 'objects made  *100 ' "$T/out" && grep -q 'objects freed  *100$' "$T/out"; then ok "run --stats (compiled counts objects)"; else bad "run --stats"; fi
# the IR optimizer (--opt, off by default) removes retain/release pairs and the output stays the same
cat > "$T/q.texel" <<'TX'
class Buf
  bytes: array[uint8_t] = []

  fn add(self, c: uint8_t)
    self.bytes.push(c)

fn main()
  let b = Buf.new()
  for i in 0..100
    b.add(7)
  print("#{b.bytes.len}")
TX
$TEXELC run --stats "$T/q.texel" > "$T/plain" 2>&1
$TEXELC run --stats --opt "$T/q.texel" > "$T/opt" 2>&1
r0=$(grep -E '^ *retains' "$T/plain" | awk '{print $2}'); r1=$(grep -E '^ *retains' "$T/opt" | awk '{print $2}')
cp "$T/opt" "$T/out"
if grep -q '^100$' "$T/opt" && [ -n "$r0" ] && [ -n "$r1" ] && [ "$r1" -lt "$r0" ]; then ok "run --opt (retains $r0 -> $r1)"; else bad "run --opt (retains $r0 -> $r1)"; fi
if build/texelc run --jit --stats "$T/p.texel" > "$T/out" 2>&1 || grep -q 'no libtcc' "$T/out"; then
  if grep -q 'no libtcc' "$T/out"; then echo "tools: run --jit --stats skipped (no libtcc)"
  elif grep -q 'objects made  *100 ' "$T/out"; then ok "run --jit --stats"; else bad "run --jit --stats"; fi
fi
# the interpreter: a table with the program's functions and the same counts
$TEXELC run --interp --stats "$T/p.texel" > "$T/out" 2>&1
if grep -q '^4950$' "$T/out" && grep -q 'texel profile (interpreter)' "$T/out" && grep -Eq '^  make  +100 ' "$T/out" && grep -q 'objects made 100,' "$T/out"; then ok "run --interp --stats (profile)"; else bad "run --interp --stats"; fi
# the phases of the compiler
$TEXELC build --time -O 0 "$T/p.texel" -o "$T/p" > "$T/out" 2>&1
if [ "$(grep -c '^texelc time:' "$T/out")" = 5 ] && "$T/p" | grep -q '^4950$'; then ok "build --time (five phases)"; else bad "build --time"; fi
# perf: only where it can record
if command -v perf > /dev/null && perf record -q -e cpu-clock:u -o "$T/probe.data" true > /dev/null 2>&1; then
  $TEXELC prof "$T/p.texel" > "$T/out" 2>&1
  if grep -q '^by library:' "$T/out" && grep -q '^by function:' "$T/out" && grep -q '^by source line:' "$T/out"; then ok "prof (perf)"; else bad "prof"; fi
else echo "tools: prof skipped (perf cannot record here)"; fi
# line numbers still come out right after the line table was precomputed: an error three lines in names line 3
printf 'fn main()\n  let a = 1\n  let b: str = a\n' > "$T/e.texel"
$TEXELC build "$T/e.texel" -o "$T/e" > "$T/out" 2>&1
if grep -q 'e.texel:3:' "$T/out"; then ok "error positions"; else bad "error positions"; fi
# `check`: one-line errors for editors, silent success
$TEXELC check "$T/e.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 1 ] && [ "$(wc -l < "$T/out")" = 1 ] && grep -Eq "e.texel:3:[0-9]+: error: " "$T/out"; then ok "check (file:line:col: error:)"; else bad "check error format: $(cat "$T/out")"; fi
printf 'fn main()\n  print("x")\n' > "$T/g.texel"
if $TEXELC check "$T/g.texel" > "$T/out" 2>&1 && [ ! -s "$T/out" ]; then ok "check (silent on success)"; else bad "check on a good file"; fi
# `fmt`: trailing spaces, blank runs, CRLF and the final newline; --check does not write; the result is a fixpoint; comments and code stay where they are
printf 'fn main()  \r\n\n\n\n\n  # keep  me\n  print("a  b")   \n\n\n' > "$T/m.texel"
cp "$T/m.texel" "$T/m0.texel"
if $TEXELC fmt --check "$T/m.texel" > /dev/null 2>&1; then bad "fmt --check said a messy file is clean"; elif cmp -s "$T/m.texel" "$T/m0.texel"; then ok "fmt --check (exit 1, writes nothing)"; else bad "fmt --check wrote"; fi
$TEXELC fmt "$T/m.texel" > /dev/null 2>&1
printf 'fn main()\n\n\n  # keep  me\n  print("a  b")\n' > "$T/m1.texel"
if cmp -s "$T/m.texel" "$T/m1.texel"; then ok "fmt (whitespace only, a string keeps its spaces)"; else bad "fmt result: $(cat -A "$T/m.texel")"; fi
if $TEXELC fmt --check "$T/m.texel" > /dev/null 2>&1; then ok "fmt (idempotent)"; else bad "fmt not idempotent"; fi
# tabs: between the things of a line they are space and `fmt` keeps them; a line of only spaces and tabs is blank, and `fmt` empties it
printf 'fn\tmain()\n  let\tx\t=\t2\t# two\n\t \t\n  print("#{x}")\n' > "$T/t.texel"
$TEXELC run "$T/t.texel" > "$T/out" 2>&1
if [ "$(cat "$T/out")" = "2" ]; then ok "tabs between the things of a line, and a blank line of tabs"; else bad "tabbed program"; fi
cp "$T/t.texel" "$T/t0.texel"; $TEXELC fmt "$T/t.texel" > /dev/null 2>&1
if [ "$(diff "$T/t0.texel" "$T/t.texel" | grep -c '^[<>]')" = 2 ] && grep -q 'let	x	=	2	# two' "$T/t.texel"; then ok "fmt keeps inline tabs, empties a blank line of tabs"; else bad "fmt and tabs: $(cat -A "$T/t.texel")"; fi
# `fmt` spacing: tokens get the spaces the style wants, nothing else moves, the program means the same, and the result is a fixpoint
cat > "$T/sp0.texel" <<'TX'
import std/str
struct P
  x:int
  y:int
fn <(a: P, b: P): bool = a.x<b.x
fn add(a:int,b:int):int
  return a+b*2-1
fn main()
  let p = P(x:1,y:2)
  let s = add( 1 ,2 )
  let t = s-1
  let u = -s
  let v = [ 1,2 , 3 ]
  let w = p . x
  let ok = (s>t&&u<t)||false
  let z:int=5
  let aligned = 1      # kept
  print( "#{s} #{t} #{u} #{v[0]} #{w} #{ok} #{z}" ) ; print("done")
TX
cp "$T/sp0.texel" "$T/sp.texel"
$TEXELC run "$T/sp0.texel" > "$T/sp0.out" 2>/dev/null
$TEXELC fmt "$T/sp.texel" > /dev/null 2>&1
$TEXELC run "$T/sp.texel" > "$T/sp.out" 2>/dev/null
if cmp -s "$T/sp0.out" "$T/sp.out" && [ "$(head -1 "$T/sp.out")" = "4 3 -4 1 1 true 5" ]; then ok "fmt spacing: the program prints the same"; else bad "fmt spacing changed the program: $(cat "$T/sp.out")"; fi
for want in 'import std/str' '  x: int' 'fn add(a: int, b: int): int' 'fn <(a: P, b: P): bool = a.x < b.x' '  return a + b*2 - 1' '  let p = P(x: 1, y: 2)' '  let s = add(1, 2)' '  let t = s - 1' '  let u = -s' '  let v = [1, 2, 3]' '  let w = p.x' '  let ok = (s > t && u < t) || false' '  let z: int = 5' '  let aligned = 1      # kept'; do
  if ! grep -qxF -- "$want" "$T/sp.texel"; then bad "fmt spacing: missing the line  $want"; fi
done
if $TEXELC fmt --check "$T/sp.texel" > /dev/null 2>&1; then ok "fmt spacing (lines as the style wants them, idempotent)"; else bad "fmt spacing not idempotent"; fi
# `fmt --wrap N` breaks a long line after a comma inside brackets, indented four more, keeps a trailing comment, and changes nothing else
cat > "$T/wr0.texel" <<'TX'
fn total(a: int, b: int, c: int, d: int, e: int, f: int): int
  return a + b + c + d + e + f
fn main()
  let r = total(1000000, 2000000, 3000000, 4000000, 5000000, 6000000)    # a comment that stays
  print("#{r}")
TX
cp "$T/wr0.texel" "$T/wr.texel"
$TEXELC fmt --wrap 70 "$T/wr.texel" > /dev/null 2>&1
$TEXELC run "$T/wr.texel" > "$T/wr.out" 2>&1
if [ "$(cat "$T/wr.out")" = "21000000" ] && grep -qxF '      6000000)    # a comment that stays' "$T/wr.texel" && [ "$(wc -l < "$T/wr.texel")" = 6 ] && ! awk 'length > 70 && !/#/' "$T/wr.texel" | grep -q .; then ok "fmt --wrap (breaks after a comma, keeps the comment, same result)"; else bad "fmt --wrap: $(cat "$T/wr.texel")"; fi
cp "$T/wr.texel" "$T/wr1.texel"; $TEXELC fmt --wrap 70 "$T/wr.texel" > /dev/null 2>&1
if cmp -s "$T/wr.texel" "$T/wr1.texel"; then ok "fmt --wrap (idempotent)"; else bad "fmt --wrap not idempotent"; fi
# the repository's own sources are in style (the error tests are skipped: some do not lex on purpose)
if $TEXELC fmt --check std/*.texel vendor/*.texel selfhost/*.texel docs/examples/*.texel $(ls tests/programs/*.texel tests/texelc/*.texel | grep -v '/error_') bench/*.texel bench/programs/*.texel apps/*/*.texel > "$T/out" 2>&1; then ok "fmt --check on the repository"; else bad "sources out of style: $(head -3 "$T/out")"; fi
# the glass-box commands: `tokens`, `ast` and `expand` show what each front-end stage sees, and fail on a bad file the way the checker does
cat > "$T/gb.texel" <<'TX'
macro twice(e)
  quote
    $e
    $e
fn main()
  let s = "n=#{1 + 2}"
  twice(print(s))
TX
$TEXELC tokens "$T/gb.texel" > "$T/out" 2>&1
if grep -q '^1:1  Kw  "macro"  (starts a line, indent 1)$' "$T/out" && grep -q '^6:11  Str  ""  \[T"n=" E"1 + 2"\]$' "$T/out"; then ok "tokens (layout and string holes)"; else bad "tokens"; fi
$TEXELC ast "$T/gb.texel" > "$T/out" 2>&1
if grep -q '^  Macro twice  @1:1$' "$T/out" && grep -q '^    Block  @6:3$' "$T/out" && grep -q '^      Call  @7:3$' "$T/out" && grep -q '^            Binary +  @6:16$' "$T/out"; then ok "ast (one node per line, with positions)"; else bad "ast"; fi
$TEXELC expand "$T/gb.texel" > "$T/out" 2>&1
if [ "$(grep -c '^    print(s)$' "$T/out")" = 2 ] && ! grep -q 'macro' "$T/out"; then ok "expand (the macro is gone, its code is in)"; else bad "expand"; fi
printf 'fn main()\n  let x = (1 +\n' > "$T/gbbad.texel"
$TEXELC ast "$T/gbbad.texel" > "$T/out" 2>&1; rc1=$?
$TEXELC expand "$T/gbbad.texel" > "$T/out2" 2>&1; rc2=$?
$TEXELC tokens "$T/nothing.texel" > "$T/out3" 2>&1; rc3=$?
if [ $rc1 = 1 ] && [ $rc2 = 1 ] && [ $rc3 = 2 ] && grep -q 'expected an expression' "$T/out" && grep -q 'expected an expression' "$T/out2" && grep -q 'cannot read' "$T/out3"; then ok "tokens, ast, expand: errors and status"; else bad "glass-box errors: $rc1 $rc2 $rc3"; fi
# `--safe`: the one-line summary on a clean run, the leak report (exit 102) on a leaking one, and the unsafe report
$TEXELC run --safe "$T/g.texel" > "$T/out" 2>&1
if grep -q '^x$' "$T/out" && grep -q 'texelc: --safe: ran clean with the IR rules' "$T/out"; then ok "run --safe (clean)"; else bad "run --safe: $(cat "$T/out")"; fi
$TEXELC run --safe --interp "$T/g.texel" 2>&1 | grep -q 'checked memory from `alloc`' && ok "run --safe --interp" || bad "run --safe --interp"
$TEXELC run --safe tests/texelc/leak_report.texel > "$T/out" 2>&1; rc=$?
if [ $rc = 102 ] && grep -q 'allocated at leak_report.texel:' "$T/out" && ! grep -q -- '--safe: ran clean' "$T/out"; then ok "run --safe (a leak: exit 102, with sites)"; else bad "run --safe on a leak: rc=$rc"; fi
$TEXELC check --unsafe-report docs/examples/04_memory.texel > "$T/out" 2>&1
if grep -q '04_memory.texel:25: unsafe in `sum_raw`' "$T/out" && grep -q '^unsafe: 2 block(s) in your files' "$T/out"; then ok "check --unsafe-report"; else bad "unsafe report: $(cat "$T/out")"; fi
cat > "$T/w.texel" <<'TX'
fn here(): i32*
  var x: i32 = 1
  unsafe
    return &x

@allow(unused_variable)
fn quiet()
  let hushed = 1

fn main()
  let unused = 2
  let _kept = 3
  quiet()
  let p = unsafe here()
  print("#{p == NULL}")
  return
  print("no")
TX
$TEXELC check "$T/w.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'w.texel:4:12: warning: .*\[escaping-local\]' "$T/out" && grep -q 'w.texel:11:7: warning: `unused` is never used \[unused-variable\]' "$T/out" && grep -q 'w.texel:17:3: warning: .*\[unreachable-code\]' "$T/out" && [ "$(grep -c 'warning:' "$T/out")" = 3 ]; then ok "warnings, @allow and _names"; else bad "warnings: rc=$rc $(cat "$T/out")"; fi
$TEXELC check --deny-warnings "$T/w.texel" > "$T/out" 2>&1; rc=$?
[ $rc = 1 ] && ok "--deny-warnings" || bad "--deny-warnings: rc=$rc"
# `alloc` that is never freed; freeing, returning, storing or passing it on is quiet
cat > "$T/nf.texel" <<'TX'
class Keep
  p: int* = NULL

fn lost()
  unsafe
    let a = alloc(int, 4)              # warns
    a[0] = 1
    if a != NULL
      print(a[0] + *a)

fn freed()
  unsafe
    let b = alloc(int, 4)
    defer free(b)
    b[0] = 2
    print(b[0])

fn given(): int*
  unsafe
    let c = alloc(int, 4)
    c[0] = 3
    return c

fn stored(k: Keep)
  unsafe
    let d = alloc(int, 4)
    k.p = d

fn main()
  lost()
  freed()
  let k = Keep.new()
  stored(k)
  unsafe
    free(given())
    free(k.p)
TX
$TEXELC check "$T/nf.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'nf.texel:6:9: warning: `a` is never freed \[not-freed\]' "$T/out" && [ "$(grep -c 'warning:' "$T/out")" = 1 ]; then ok "not-freed warning"; else bad "not-freed: rc=$rc $(cat "$T/out")"; fi
# the same for what C gives back: libc by name, other libraries with `closed by`; using it through C is not giving it back
cat > "$T/cr.texel" <<'TX'
import c "stdio.h" as io
  fn tmpfile() closed by fclose
import c "stdlib.h" as lib
  fn getenv(name) closed by abs

class Keep
  f: c.void* = NULL

fn lost()
  unsafe
    let a = io.tmpfile()               # warns
    if a != NULL
      io.fputs("x", a)
    let b = io.fopen("/dev/null", "r") # warns: libc pair
    if b != NULL
      io.fgetc(b)
    let m = lib.malloc(8)              # warns

fn kept(k: Keep)
  unsafe
    let c = io.tmpfile()
    if c != NULL
      defer io.fclose(c)
      io.fputs("x", c)
    let d = lib.malloc(8)
    lib.free(d)
    let e = lib.malloc(8)
    let g = lib.realloc(e, 16)
    k.f = g

fn main()
  lost()
  let k = Keep.new()
  kept(k)
  unsafe
    lib.free(k.f)
TX
$TEXELC check "$T/cr.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q '`a` is never given to `fclose` \[not-freed\]' "$T/out" && grep -q '`b` is never given to `fclose`' "$T/out" && grep -q '`m` is never given to `free`' "$T/out" && [ "$(grep -c 'not-freed' "$T/out")" = 3 ]; then ok "not-freed: C resources"; else bad "not-freed C: rc=$rc $(cat "$T/out")"; fi
# a written file that nothing closes: the error of that last step would be lost
printf '%s\n' 'import std/fs' 'fn lost(): Result[bool, fs.IoError]' '  let a = fs.open("x", "w")?' '  a.write("1")?' '  let b = fs.open("x", "w")?' '  b.write("2")?' '  b.close()?' '  let c = fs.open("x")?' '  print(c.read_all()?)' '  return ok(true)' 'fn main()' '  match fs.open("x", "a")' '    | ok(d) => print(d.write("3").is_ok())' '    | err(e) => print(e.path)' '  let _ = lost()' > "$T/lw.texel"
$TEXELC check "$T/lw.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'lw.texel:3:7: warning: `a` is written to' "$T/out" && grep -q '`d` is written to' "$T/out" && [ "$(grep -c 'close-unchecked' "$T/out")" = 2 ]; then ok "close-unchecked warning"; else bad "close-unchecked: rc=$rc $(cat "$T/out")"; fi
# recursion past the end of the stack says so (POSIX), and a C result that reports failure is not dropped in silence
printf '%s\n' 'fn f(n: int): int' '  var pad: array[int] = [n]' '  let r = f(n + 1)' '  return r + pad[0]' 'fn main()' '  print("#{f(0)}")' > "$T/so.texel"
$TEXELC run "$T/so.texel" > "$T/out" 2>&1; rc=$?
if [ $rc = 101 ] && grep -q 'texel: stack overflow' "$T/out"; then ok "stack overflow message"; else bad "stack overflow: rc=$rc"; fi
printf '%s\n' 'import c "stdio.h" as io' 'fn main()' '  unsafe' '    io.remove(c_str("/nonexistent/x"))' '    let _ = io.remove(c_str("/nonexistent/x"))' > "$T/cr.texel"
$TEXELC check "$T/cr.texel" > "$T/out" 2>&1
if [ "$(grep -c 'c-result-ignored' "$T/out")" = 1 ]; then ok "warning: an ignored C result"; else bad "c-result-ignored"; fi

# shadowed variables, unused parameters, float equality: what warns, and what stays quiet
cat > "$T/w.texel" <<'TX'
fn twice(a: int, extra: int): int = a * 2
fn first(x: int, y: int): int = x
fn main()
  let x = 1
  let f: f64 = 0.1
  if true
    let x = x + 1
    print("#{x}")
  if true
    let x = 5
    print("#{x}")
  print("#{f + 0.2 == 0.3} #{f + 0.2 == f} #{f != f} #{twice(x, 0)}")
  let g = first
  print("#{g(1, 2)}")
TX
$TEXELC check "$T/w.texel" > "$T/out" 2>&1
got=$(grep -oE ':[0-9]+:[0-9]+: warning:.*\[[a-z-]+\]' "$T/out" | sed -E 's/^:([0-9]+):.*\[([a-z-]+)\]$/\1 \2/' | tr '\n' ',')
if [ "$got" = "1 unused-parameter,10 shadowed-variable,12 float-equality," ]; then ok "warnings: shadowing, unused parameters, float =="; else bad "new warnings: $got"; fi
printf '%s\n' 'type Id = distinct int' 'fn main()' '  var a = Id(2)' '  a *= a' '  print("#{a * a} #{a / a} #{a * 2} #{2 * a} #{a + a}")' > "$T/w.texel"
$TEXELC check "$T/w.texel" > "$T/out" 2>&1
got=$(grep -oE ':[0-9]+:[0-9]+: warning:.*\[[a-z-]+\]' "$T/out" | sed -E 's/^:([0-9]+):.*\[([a-z-]+)\]$/\1 \2/' | tr '\n' ',')
if [ "$got" = "4 distinct-math,5 distinct-math,5 distinct-math," ]; then ok "warnings: distinct times distinct"; else bad "distinct-math: $got"; fi

# --measure: calls, allocations and marks per function, saved, and two saved runs compared
printf '%s\n' 'fn make(n: int): str = "item #{n}"' 'fn main()' '  var t = 0' '  @measure "loop"' '    for i in 0..300' '      if i == 200' '        break' '      t += make(i).len as int' '  print(t)' > "$T/m.texel"
tx=$(realpath "$TEXELC")
(cd "$T" && "$tx" run --measure m.texel > out 2>&1 && "$tx" run --measure m.texel > /dev/null 2>&1 && "$tx" measure m.measure.prev.json m.measure.json > cmp 2>&1)
if grep -qE '^ +200 .* 200 +[0-9.]+  m.texel: make$' "$T/out" && grep -q 'm.texel: main @loop$' "$T/out" && grep -q '^wall ms: ' "$T/cmp"; then ok "run --measure counts, and measure compares"; else bad "run --measure"; fi

# fs.stdin(): reads what is piped in, an empty input is empty, and closing it leaves descriptor 0 open for the next handle
printf '%s\n' 'import std/fs' 'fn main()' '  let a = fs.stdin()' '  let text = a.read_all() ?? "?"' '  let _ = a.close()' '  let b = fs.stdin()' '  let rest = b.read_all() ?? "?"' '  print("#{text.len} #{rest.len}")' > "$T/si.texel"
if [ "$(printf 'abcdef' | "$TEXELC" run "$T/si.texel" 2>&1)" = "6 0" ] && [ "$("$TEXELC" run "$T/si.texel" < /dev/null 2>&1)" = "0 0" ]; then ok "fs.stdin reads a pipe and survives close"; else bad "fs.stdin"; fi

# --measure on a program that uses a macro (the `cli` block runs in the interpreter while compiling, which has no measure frames)
printf '%s\n' 'import std/cli' 'fn main()' '  let args = ["m"]' '  cli("m")' '    opt(n, int, "-n", "--n", "a number", 3)' '    action()' '      print("n is #{n}")' > "$T/mm.texel"
(cd "$T" && "$tx" run --measure mm.texel > out2 2>&1)
if grep -q '^n is 3$' "$T/out2" && grep -q 'mm.texel: main$' "$T/out2"; then ok "run --measure with a macro"; else bad "run --measure with a macro: $(head -3 "$T/out2")"; fi

# a program with no C import never loads libclang (with LLVM, about 40 MB); LD_DEBUG is glibc's, so elsewhere nothing is listed
printf '%s\n' 'fn main()' '  print(1)' > "$T/h.texel"
LD_DEBUG=libs $TEXELC run --interp "$T/h.texel" > "$T/out" 2>&1
if grep -qx 1 "$T/out" && ! grep -q 'find library=libclang' "$T/out"; then ok "libclang is not loaded without a C import"; else bad "libclang loaded at startup"; fi

exit $fail
