import std/os, std/strutils
type Node = ref object
  left, right: Node
proc build(d: int): Node =
  if d == 0: return Node()
  Node(left: build(d - 1), right: build(d - 1))
proc check(n: Node, d: int): int =
  if d == 0: 1 else: 1 + check(n.left, d - 1) + check(n.right, d - 1)
let maxDepth = if paramCount() >= 1: parseInt(paramStr(1)) else: 10
var total = 0
var d = 4
while d <= maxDepth:
  let iters = 1 shl (maxDepth - d + 4)
  for i in 0 ..< iters: total += check(build(d), d)
  d += 4
let longLived = build(maxDepth)
echo total, " ", check(longLived, maxDepth)
