import std/os, std/strutils, std/tables
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 1000
var m = initTable[int, int]()
var x = 12345
for i in 0 ..< n:
  x = (x * 48271) mod 2147483647
  let k = (x div 8) mod n
  m[k] = m.getOrDefault(k) + 1
var sum = 0
for k, v in m: sum += v * v
echo sum, " ", m.len
