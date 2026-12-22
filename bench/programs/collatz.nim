import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 100000
var best, bestSteps = 0
var start = 1
while start < n:
  var x = start
  var steps = 0
  while x != 1:
    x = if x mod 2 == 0: x div 2 else: 3 * x + 1
    inc steps
  if steps > bestSteps:
    bestSteps = steps
    best = start
  inc start
echo best, " ", bestSteps
