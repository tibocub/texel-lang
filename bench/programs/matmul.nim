import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 100
var a, b, c = newSeq[float](n * n)
for i in 0 ..< n:
  for j in 0 ..< n:
    a[i * n + j] = float((i + j) mod 10 + 1) * 0.25
    b[i * n + j] = float((i * 2 + j) mod 7 + 1) * 0.5
for i in 0 ..< n:
  for j in 0 ..< n:
    var s = 0.0
    for k in 0 ..< n:
      s += a[i * n + k] * b[k * n + j]
    c[i * n + j] = s
var trace = 0.0
for i in 0 ..< n: trace += c[i * n + i]
echo formatFloat(trace, ffDecimal, 3), " ", formatFloat(c[n * n - 1], ffDecimal, 3)
