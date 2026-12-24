#!/bin/sh
# The debuggers: `texelc dbg` (interpreter), the REPL's :break / :debug, and `texelc debug` (gdb on the compiled program).
cd "$(dirname "$0")/.."
T=./build/texelc
fail=0
check() {  # name, got, want
  if [ "$2" != "$3" ]; then echo "FAIL debug: $1"; echo "--- want"; echo "$3"; echo "--- got"; echo "$2"; fail=1; fi
}

got=$(printf 'break fib\nrun\nbt\nlocals\nprint n * 10\nprint n = 5\nprint n\nquit\n' | $T dbg tests/debug/session.texel 2>&1)
check "function breakpoint, backtrace, print, assign" "$got" "texel debugger: \`help\` lists the commands; \`run\` starts the program, \`start\` stops at the first line of main
breakpoint on entering fib
[function breakpoint] fib at session.texel:6
    6 |   if n < 2
* #0 fib at session.texel:6
  #1 main at session.texel:16
n = 3
30
5"

got=$(printf 'break 16\nrun\nprint i\ncontinue\nprint i\ncontinue\nprint i\ncontinue\n' | $T dbg tests/debug/session.texel 2>&1 | grep -v '^ ')
check "a breakpoint in a loop stops every pass" "$got" "texel debugger: \`help\` lists the commands; \`run\` starts the program, \`start\` stops at the first line of main
breakpoint at session.texel:16
[breakpoint] main at session.texel:16
0
[breakpoint] main at session.texel:16
1
[breakpoint] main at session.texel:16
2
total 10 3
[the program exited with status 0]"

got=$(printf 'start\nnext\nnext\nnext\nprint p\nprint [p, p]\nstep\nbt\nfinish\ncontinue\n' | $T dbg tests/debug/session.texel 2>&1 | grep -vE '^ +[0-9]+ [|]')
check "start, next, step, finish, structs and arrays" "$got" "texel debugger: \`help\` lists the commands; \`run\` starts the program, \`start\` stops at the first line of main
[function breakpoint] main at session.texel:13
[next] main at session.texel:14
[next] main at session.texel:15
[next] main at session.texel:16
P(x: 3, y: 4)
[P(x: 3, y: 4), P(x: 3, y: 4)]
[step] fib at session.texel:6
* #0 fib at session.texel:6
  #1 main at session.texel:16
[finish] main at session.texel:16
total 10 3
[the program exited with status 0]"

got=$(printf 'run\nbt\nlocals\nup\nprint xs\nprint sum\ncontinue\n' | $T dbg tests/debug/abort.texel 2>&1)
check "post-mortem at an abort" "$got" "texel debugger: \`help\` lists the commands; \`run\` starts the program, \`start\` stops at the first line of main
[the program aborted: division by zero] divide at abort.texel:2
    2 |   a / b
* #0 divide at abort.texel:2
  #1 main at abort.texel:8
a = 100
b = 0
#1 main at abort.texel:8
    8 |     sum += divide(100, x)
[10, 5, 0]
30
texel: division by zero at abort.texel:2
[the program exited with status 101]"

got=$(printf 'fn half(n: int): int\n  n / (n - 3)\n\nlet a = 5\n:debug on\nhalf(a - 2)\nbt\nprint n\nquit\nhalf(a)\n:break half\nhalf(10)\nlocals\ncontinue\n' | $T repl 2>&1)
check "repl: post-mortem and function breakpoint" "$got" "stopping at aborts: on
[the program aborted: division by zero] half at <repl>:2
    2 |   n / (n - 3)
* #0 half at <repl>:2
  #1 repl_input at <repl>:4
3
2
breakpoint on entering half
[function breakpoint] half at <repl>:2
    2 |   n / (n - 3)
n = 10
1"

if command -v gdb >/dev/null 2>&1; then
  got=$(printf 'break 8\ncontinue\ninfo locals\nquit\ny\n' | $T debug tests/debug/gdb.texel 2>&1 | sed 's/^(gdb) //' | grep -E '^(name|xs|p) =')
  check "gdb: texel source lines and pretty-printed str/array" "$got" 'name = "texel"
xs = array[3] = {1, 2, 3}
p = {x = 4}'
else echo "debug: gdb not installed, skipping the gdb check"; fi
[ $fail = 0 ] && echo "debug ok"
exit $fail
