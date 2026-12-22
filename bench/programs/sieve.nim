import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 1000000
var flags = newSeq[bool](n + 1)
for i in 0 .. n: flags[i] = true
var count = 0
for i in 2 .. n:
  if flags[i]:
    inc count
    var j = i * 2
    while j <= n:
      flags[j] = false
      j += i
echo count
