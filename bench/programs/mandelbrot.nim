import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 200
var inside = 0
for py in 0 ..< n:
  for px in 0 ..< n:
    let cr = 2.0 * float(px) / float(n) - 1.5
    let ci = 2.0 * float(py) / float(n) - 1.0
    var zr, zi = 0.0
    var i = 0
    while i < 50 and zr * zr + zi * zi <= 4.0:
      let t = zr * zr - zi * zi + cr
      zi = 2.0 * zr * zi + ci
      zr = t
      inc i
    if i == 50: inc inside
echo inside
