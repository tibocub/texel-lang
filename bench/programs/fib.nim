import std/os, std/strutils
var calls = 0
proc fib(n: int): int =
  inc calls
  if n < 2: n else: fib(n - 1) + fib(n - 2)
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 30
let r = fib(n)
echo r, " ", calls
