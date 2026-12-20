#!/bin/sh
# Piped REPL sessions: what each input prints, and that state survives (or does not change on an error).
cd "$(dirname "$0")/.."
fail=0
check() {  # name, input, expected stdout
  got=$(printf '%s\n' "$2" | ./build/texel repl 2>&1)
  if [ "$got" != "$3" ]; then echo "FAIL repl: $1"; echo "  want: $3"; echo "  got:  $got"; fail=1; fi
}
check "expressions and variables" 'let x = 10
x * 2
var s = "hi"
s = s + "!"
s' '20
hi!'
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
:vars' 'q: int32_t  (let)'
[ $fail = 0 ] && echo "repl ok"
exit $fail
