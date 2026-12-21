#!/bin/bash
# The debugger written in texel (texelc dbg, texelc repl) must behave like the Nim one (texel dbg, texel repl): the same command script gives
# the same output. The scripts are the ones tests/debug.sh checks against fixed text.
here=$(cd "$(dirname "$0")/.." && pwd)
texel=$here/build/texel
texelc=$here/build/texelc
[ -x "$texelc" ] || { echo "debug same: skipped (no build/texelc)"; exit 0; }
cd "$here"
n=0; bad=0
same() {  # name, command words (after the tool name), input
  a=$(printf "$3" | "$texel" $2 2>&1); b=$(printf "$3" | "$texelc" $2 2>&1)
  n=$((n+1))
  if [ "$a" != "$b" ]; then bad=$((bad+1)); echo "DIFFER: $1"; diff <(echo "$a") <(echo "$b") | head -10; fi
}
S="dbg tests/debug/session.texel"; A="dbg tests/debug/abort.texel"
same "function breakpoint, backtrace, print, assign" "$S" 'break fib\nrun\nbt\nlocals\nprint n * 10\nprint n = 5\nprint n\nquit\n'
same "a breakpoint in a loop stops every pass" "$S" 'break 16\nrun\nprint i\ncontinue\nprint i\ncontinue\nprint i\ncontinue\n'
same "start, next, step, finish, structs and arrays" "$S" 'start\nnext\nnext\nnext\nprint p\nprint [p, p]\nstep\nbt\nfinish\ncontinue\n'
same "post-mortem at an abort" "$A" 'run\nbt\nlocals\nup\nprint xs\nprint sum\ncontinue\n'
same "help, unknown, info, delete, list, frame" "$S" 'help\nfoo\nbreak 6\nbreak fib\ninfo break\ndelete 1\ninfo break\ndelete\nstart\nlist\nup\ndown\nframe 0\ninfo locals\nprint 1 / 0\nprint n\nquit\n'
same "print of a missing name, a closure and bad commands" "$S" 'start\nprint nope\nprint fn(q: int) q\nbreak nofunc\ndelete x\nstep\nstep\nstep\nlocals\nquit\n'
same "repl: post-mortem and function breakpoint" "repl" 'fn half(n: int): int\n  n / (n - 3)\n\nlet a = 5\n:debug on\nhalf(a - 2)\nbt\nprint n\nquit\nhalf(a)\n:break half\nhalf(10)\nlocals\ncontinue\n'
same "repl: breaks and delete" "repl" 'fn f(n: int): int = n + 1\n:break f\n:breaks\nf(1)\nn\ncontinue\n:delete\n:breaks\nf(2)\n'
echo "debug same: $n scripts, $bad differ"
[ $bad -eq 0 ]
