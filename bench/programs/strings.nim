import std/os, std/strutils
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 1000
var s = ""
for i in 0 ..< n:
  s.add($i)
  s.add(' ')
var words, digits = 0
for c in s:
  if c >= '0' and c <= '9': digits += ord(c) - ord('0')
  elif c == ' ': inc words
echo s.len, " ", words, " ", digits
