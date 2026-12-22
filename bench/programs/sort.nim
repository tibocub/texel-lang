import std/os, std/strutils
proc quicksort(a: var seq[int], lo, hi: int) =
  var i = lo
  var j = hi
  let p = a[(lo + hi) div 2]
  while i <= j:
    while a[i] < p: inc i
    while a[j] > p: dec j
    if i <= j:
      swap(a[i], a[j])
      inc i
      dec j
  if lo < j: quicksort(a, lo, j)
  if i < hi: quicksort(a, i, hi)
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 1000
var a = newSeq[int](n)
var x = 12345
for i in 0 ..< n:
  x = (x * 48271) mod 2147483647
  a[i] = x mod 1000000
quicksort(a, 0, n - 1)
var sum = 0
for i in 0 ..< n: sum += a[i] * (i mod 10 + 1)
echo sum, " ", a[0], " ", a[n - 1]
