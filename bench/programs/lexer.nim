import std/os, std/strutils
proc isSpace(c: char): bool {.inline.} = c == ' ' or c == '\t' or c == '\n' or c == '\r'
proc isDigit(c: char): bool {.inline.} = c >= '0' and c <= '9'
proc isAlpha(c: char): bool {.inline.} = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
proc isAlnum(c: char): bool {.inline.} = isAlpha(c) or isDigit(c)
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 100
let snippet = "fn compute_total(items, rate) { let x1 = items[i] * 3.14 + rate; if (x1 >= 100) return x1 - 42; }\n"
let s = snippet.repeat(n)
let len = s.len
var i = 0
var idents, numbers, puncts, h = 0
while i < len:
  let c = s[i]
  if isSpace(c): inc i
  elif isAlpha(c) or c == '_':
    while i < len and (isAlnum(s[i]) or s[i] == '_'):
      h = (h * 31 + ord(s[i])) mod 1000003
      inc i
    inc idents
  elif isDigit(c):
    while i < len and (isDigit(s[i]) or s[i] == '.'): inc i
    inc numbers
  else:
    inc puncts
    inc i
echo idents, " ", numbers, " ", puncts, " ", h
