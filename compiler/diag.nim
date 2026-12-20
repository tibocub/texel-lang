## Diagnostics: one error type with a source span, rendered rustc-style.
import std/strutils

type
  TexelError* = object of CatchableError
    lo*, hi*: int      ## byte offsets into the source
    hint*: string

proc newErr*(msg: string, lo, hi: int, hint = ""): ref TexelError =
  result = newException(TexelError, msg)
  result.lo = lo
  result.hi = max(hi, lo + 1)
  result.hint = hint

proc lineCol*(src: string, pos: int): tuple[line, col: int] =
  ## 1-based line and column (in bytes) of a byte offset.
  var line = 1
  var start = 0
  for i in 0 ..< min(pos, src.len):
    if src[i] == '\n':
      inc line
      start = i + 1
  (line, pos - start + 1)

proc render*(file, src: string, e: ref TexelError): string =
  let (line, col) = lineCol(src, e.lo)
  var ls = e.lo
  while ls > 0 and src[ls - 1] != '\n': dec ls
  var le = e.lo
  while le < src.len and src[le] != '\n': inc le
  let text = src[ls ..< le]
  let width = max(1, min(e.hi, le) - e.lo)
  let gutter = ($line).len
  result = "error: " & e.msg & "\n" &
           " ".repeat(gutter) & "--> " & file & ":" & $line & ":" & $col & "\n" &
           " ".repeat(gutter + 1) & "|\n" &
           $line & " | " & text & "\n" &
           " ".repeat(gutter + 1) & "| " & " ".repeat(col - 1) & "^".repeat(width)
  if e.hint.len > 0: result.add " " & e.hint

# ---- several source files in one address space ----
# Every node's byte offsets are global: file k covers [base, base + len]. This lets a tree built from
# several modules keep one plain integer per position, and lets any error find its own file.

type
  SourceFile* = object
    name*: string        ## short name, used in `#line` and abort messages
    shown*: string       ## path shown in diagnostics
    src*: string
    base*: int
  SourceMap* = ref object
    files*: seq[SourceFile]

proc add*(sm: SourceMap, name, shown, src: string): int =
  ## Register a file; returns its base offset.
  result = (if sm.files.len == 0: 0 else: sm.files[^1].base + sm.files[^1].src.len + 1)
  sm.files.add SourceFile(name: name, shown: shown, src: src, base: result)

proc fileAt*(sm: SourceMap, pos: int): int =
  for i in countdown(sm.files.high, 0):
    if pos >= sm.files[i].base: return i
  0

proc lineAt*(sm: SourceMap, pos: int): tuple[file: string, line: int] =
  let f = sm.files[sm.fileAt(pos)]
  (f.name, lineCol(f.src, pos - f.base).line)

proc renderMap*(sm: SourceMap, e: ref TexelError): string =
  let f = sm.files[sm.fileAt(e.lo)]
  let local = newErr(e.msg, e.lo - f.base, e.hi - f.base, e.hint)
  render(f.shown, f.src, local)
