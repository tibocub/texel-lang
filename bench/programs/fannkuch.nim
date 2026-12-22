import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 7
var perm1, perm, count = newSeq[int](n + 1)
for i in 0 ..< n: perm1[i] = i
var maxFlips, checksum, permCount = 0
var r = n
var done = false
while not done:
  while r != 1:
    count[r - 1] = r
    dec r
  for i in 0 ..< n: perm[i] = perm1[i]
  var flips = 0
  var k = perm[0]
  while k != 0:
    var i = 0
    var j = k
    while i < j:
      swap(perm[i], perm[j])
      inc i
      dec j
    inc flips
    k = perm[0]
  if flips > maxFlips: maxFlips = flips
  checksum += (if permCount mod 2 == 0: flips else: -flips)
  var more = true
  while more and not done:
    if r == n:
      done = true
    else:
      let p0 = perm1[0]
      for i in 0 ..< r: perm1[i] = perm1[i + 1]
      perm1[r] = p0
      dec count[r]
      if count[r] > 0: more = false else: inc r
  inc permCount
echo checksum, " ", maxFlips
