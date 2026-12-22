import std/os, std/strutils
type
  Shape = ref object of RootObj
  Sq = ref object of Shape
    s: float
  Rect = ref object of Shape
    w, h: float
  Tri = ref object of Shape
    b, h: float
method area(s: Shape): float {.base.} = 0.0
method area(s: Sq): float = s.s * s.s
method area(s: Rect): float = s.w * s.h
method area(s: Tri): float = 0.5 * s.b * s.h
let sweeps = if paramCount() >= 1: parseInt(paramStr(1)) else: 10
var shapes: seq[Shape]
for i in 0 ..< 1000:
  let k = i mod 3
  if k == 0: shapes.add(Sq(s: float(i mod 10 + 1)))
  elif k == 1: shapes.add(Rect(w: float(i mod 7 + 1), h: float(i mod 5 + 1)))
  else: shapes.add(Tri(b: float(i mod 9 + 1), h: float(i mod 4 + 1)))
var total = 0.0
for r in 0 ..< sweeps:
  for s in shapes: total += s.area()
echo formatFloat(total, ffDecimal, 1)
