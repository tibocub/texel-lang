#!/bin/sh
# Piped REPL sessions: what each input prints, and that state survives (or does not change on an error).
cd "$(dirname "$0")/.."
fail=0
check() {  # name, input, expected stdout
  got=$(printf '%s\n' "$2" | ./build/texelc repl 2>&1)
  if [ "$got" != "$3" ]; then echo "FAIL repl: $1"; echo "  want: $3"; echo "  got:  $got"; fail=1; fi
}
check "expressions and variables" 'let x = 10
x * 2
var s = "hi"
s = s + "!"
s' '20
hi!'
check ":c prints the C of a function" 'fn twice(n: int): int = n *% 2
:c twice
:c nothing' 'TX_UNUSED static inline ptrdiff_t u_twice(ptrdiff_t n) {
  return ((ptrdiff_t)((uint64_t)n * (uint64_t)((ptrdiff_t)INT64_C(2))));
}
no function `nothing` here (a generic function has C only once a function of the session calls it)'
check "functions and redefinition" 'fn f(n: int): int = n + 1
f(1)
fn f(n: int): int = n + 100
f(1)' '2
101'
check "a failed input changes nothing" 'let a = 1
a + undefined
a
let a = 2
1 / (a - 2)
a' 'error: unknown name `undefined`
  |
2 |   a + undefined
  |       ^^^^^^^^^
1
texel: division by zero at <repl>:2
2'
check "blocks continue until an empty line" 'for i in 0..3
  print("i=#{i}")

class C
  n: int = 0
  fn up(self)
    self.n += 1

let c = C.new()
c.up()
c.up()
c.n' 'i=0
i=1
i=2
2'
check "macros run in the interpreter" 'macro twice(e)
  quote
    $e + $e

twice(21)' '42'
check "imports and enums" 'import std/math
sqrt(16.0)
enum Color
  Red
  Green

let k = Color.Green
match k
  | Red => print("r")
  | Green => print("g")
' '4
g'
check ":vars and :reset" 'let q = 1
:vars
:reset
:vars' 'q: int  (let)'
# a C source file imported into a session is compiled in memory (TinyCC) and recompiled when it changes
if ./build/texelc jit-available; then
  T=$PWD/build/texelc; D=$(mktemp -d)
  printf 'int answer(void) { return 41; }\n' > "$D/live.c"
  got=$(cd "$D" && { printf 'import c "live.c" as lv\nunsafe\n  print("#{lv.answer()}")\n\n'; sleep 1
                     printf 'int answer(void) { return 42; }\n' > live.c
                     printf 'unsafe\n  print("#{lv.answer()}")\n\n'; } | "$T" repl 2>&1)
  rm -rf "$D"
  if [ "$got" != "41
42" ]; then echo "FAIL repl: live C file"; echo "  got: $got"; fail=1; fi
fi
# std/repl with piped input: commands, quoting, help, errors, a line that is no command, and tasks run to the end
got=$(printf '%s\n' 'say a "b c" d' 'get one -n 1' 'what is this' 'get' 'help nothing' 's after' 'stop' 'say never' | ./build/texelc run --interp docs/examples/17_shell.texel 2>&1)
want='a | b c | d
fetching one
not a command: what is this
get: missing argument <name>
Usage: get [options] <name>
no command '"'"'nothing'"'"'
after
one: 1/1
one: done'
if [ "$got" != "$want" ]; then echo "FAIL repl: std/repl shell"; echo "  want: $want"; echo "  got:  $got"; fail=1; fi
[ $fail = 0 ] && echo "repl ok"
exit $fail
