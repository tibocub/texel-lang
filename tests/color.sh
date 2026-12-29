#!/bin/sh
# Colour in what texelc and std/term print: off on a pipe and under NO_COLOR, on under FORCE_COLOR or a real terminal, and only ever escapes around the
# same text (`terminal.strip` of the coloured output is the plain output).
cd "$(dirname "$0")/.."
T=${TEXELC:-build/texelc}
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
fail=0
bad() { echo "color: $1"; fail=1; }
cat > "$D/bad.texel" <<'X'
fn main()
  let x: int = "text"
  print(x)
X
cat > "$D/warn.texel" <<'X'
fn f(): int
  return 1
fn main()
  f()
X
cat > "$D/level.texel" <<'X'
import std/term
fn main()
  print("#{term.color_level(1)} #{term.color_level(2)}")
X
esc=$(printf '\033')
strip() { sed "s/$esc\\[[0-9;]*m//g"; }
env -u NO_COLOR -u FORCE_COLOR $T check "$D/bad.texel" > "$D/plain" 2>&1
grep -q "initializer of" "$D/plain" || bad "the plain error is missing: $(cat "$D/plain")"
grep -q "$esc" "$D/plain" && bad "a pipe got colour"
FORCE_COLOR=1 $T check "$D/bad.texel" > "$D/forced" 2>&1
grep -q "$esc\\[1m" "$D/forced" || bad "FORCE_COLOR=1 gave no colour"
strip < "$D/forced" | cmp -s - "$D/plain" || bad "the coloured one-line error is not the plain one plus escapes"
NO_COLOR=1 FORCE_COLOR=1 $T check "$D/bad.texel" 2>&1 | grep -q "$esc" && bad "NO_COLOR did not win over FORCE_COLOR"
FORCE_COLOR=0 $T check "$D/bad.texel" 2>&1 | grep -q "$esc" && bad "FORCE_COLOR=0 gave colour"
env -u NO_COLOR -u FORCE_COLOR $T build -O 0 "$D/bad.texel" -o "$D/x" > "$D/plain2" 2>&1
FORCE_COLOR=1 $T build -O 0 "$D/bad.texel" -o "$D/x" > "$D/forced2" 2>&1
grep -q "$esc\\[1m" "$D/forced2" || bad "the long error got no colour"
grep -q "$esc\\[34m" "$D/forced2" || bad "the gutter is not blue"
grep -q "$esc\\[31m" "$D/forced2" || bad "the error is not red"
strip < "$D/forced2" | cmp -s - "$D/plain2" || bad "the coloured long error is not the plain one plus escapes"
env -u NO_COLOR -u FORCE_COLOR $T build -O 0 "$D/warn.texel" -o "$D/x" > "$D/plain3" 2>&1
FORCE_COLOR=1 $T build -O 0 "$D/warn.texel" -o "$D/x" > "$D/forced3" 2>&1
strip < "$D/forced3" | cmp -s - "$D/plain3" || bad "the coloured error of a one-line statement differs from the plain one"
# `--color` is the command-line choice that no-color.org says may override NO_COLOR, and only it
NO_COLOR=1 $T check "$D/bad.texel" --color always 2>&1 | grep -q "$esc\\[31m" || bad "--color always did not override NO_COLOR"
env -u NO_COLOR $T check "$D/bad.texel" --color=always 2>&1 | grep -q "$esc\\[31m" || bad "--color=always on a pipe gave no colour"
FORCE_COLOR=1 $T check "$D/bad.texel" --color never 2>&1 | grep -q "$esc" && bad "--color never gave colour"
env -u NO_COLOR -u FORCE_COLOR $T check "$D/bad.texel" --color auto 2>&1 | grep -q "$esc" && bad "--color auto on a pipe gave colour"
$T check "$D/bad.texel" --color sometimes > "$D/odd" 2>&1 && bad "--color sometimes was accepted"
grep -q "always, never or auto" "$D/odd" || bad "--color sometimes: no explanation: $(cat "$D/odd")"
# an empty NO_COLOR does not count (no-color.org: "present and not an empty string")
NO_COLOR= FORCE_COLOR=1 $T check "$D/bad.texel" 2>&1 | grep -q "$esc\\[31m" || bad "an empty NO_COLOR switched colour off"
# the REPL: errors painted the same way, the text under them unchanged; the prompt in colour at a terminal, with the cursor still after its 7 columns
repl_in='let x: int = "t"
foo(1)
1 +
1 + 1'
printf '%s\n' "$repl_in" | env -u NO_COLOR -u FORCE_COLOR $T repl > "$D/rplain" 2>&1
printf '%s\n' "$repl_in" | FORCE_COLOR=1 $T repl > "$D/rforced" 2>&1
grep -q "$esc\\[31m" "$D/rforced" || bad "the REPL's errors got no colour with FORCE_COLOR"
grep -q "$esc" "$D/rplain" && bad "the REPL painted a pipe"
strip < "$D/rforced" | cmp -s - "$D/rplain" || bad "the REPL's coloured output is not the plain one plus escapes"
printf '%s\n' "$repl_in" | NO_COLOR=1 FORCE_COLOR=1 $T repl 2>&1 | grep -q "$esc" && bad "the REPL ignored NO_COLOR"
# std/term: the levels a program sees (stdout and stderr go to files here: not terminals)
got=$(env -u NO_COLOR -u FORCE_COLOR $T run "$D/level.texel" 2>/dev/null)
[ "$got" = "0 0" ] || bad "a program with no terminal sees levels '$got', not '0 0'"
got=$(FORCE_COLOR=3 $T run "$D/level.texel" 2>/dev/null)
[ "$got" = "3 3" ] || bad "FORCE_COLOR=3 gives '$got', not '3 3'"
got=$(NO_COLOR=1 FORCE_COLOR=3 $T run "$D/level.texel" 2>/dev/null)
[ "$got" = "0 0" ] || bad "NO_COLOR with FORCE_COLOR=3 gives '$got', not '0 0'"
# a real terminal, when `script` can make one: stderr is a tty, stdout is not
if command -v script > /dev/null 2>&1 && script -qec true /dev/null > /dev/null 2>&1; then
  out=$(env -u NO_COLOR -u FORCE_COLOR TERM=xterm-256color script -qec "$T check $D/bad.texel" /dev/null 2>&1)
  echo "$out" | grep -q "$esc\\[31m" || bad "a real terminal got no colour: $out"
  out=$(env -u NO_COLOR -u FORCE_COLOR TERM=dumb script -qec "$T check $D/bad.texel" /dev/null 2>&1)
  echo "$out" | grep -q "$esc" && bad "TERM=dumb got colour"
  out=$(env -u FORCE_COLOR NO_COLOR=1 TERM=xterm script -qec "$T check $D/bad.texel" /dev/null 2>&1)
  echo "$out" | grep -q "$esc" && bad "NO_COLOR on a terminal got colour"
  out=$(printf '1 + 1\n:quit\n' | env -u NO_COLOR -u FORCE_COLOR TERM=xterm-256color script -qec "$T repl" /dev/null 2>&1)
  echo "$out" | grep -q "$esc\\[1m$esc\\[32mtexel>$esc\\[39m$esc\\[22m " || bad "the REPL prompt is not bold green at a terminal"
  echo "$out" | grep -q "$esc\\[7C" || bad "the cursor is not after the 7 columns of the prompt"
  out=$(printf '1 + 1\n:quit\n' | env -u FORCE_COLOR NO_COLOR=1 TERM=xterm-256color script -qec "$T repl" /dev/null 2>&1)
  echo "$out" | grep -q "$esc\\[3[0-9]m" && bad "NO_COLOR at a terminal still coloured the prompt"
fi
[ $fail = 0 ] && echo "color ok"
exit $fail
