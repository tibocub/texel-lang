## For every example: parse, print, parse the printed text, and require the same
## tree; printing the second tree must give the identical text (the printer is a
## fixed point). Usage: roundtrip FILE...
import std/os
import ../compiler/[ast, diag, parser, printer]

var failed = 0
for path in commandLineParams():
  let src = readFile(path)
  try:
    let t1 = parseModule(src)
    let out1 = printNode(t1)
    let t2 =
      try: parseModule(out1)
      except TexelError as e:
        echo "FAIL ", path, ": the printed text does not parse"
        echo render(path & " (printed)", out1, e)
        inc failed
        continue
    let out2 = printNode(t2)
    var ok = true
    if dump(t1) != dump(t2):
      echo "FAIL ", path, ": tree changed after print + parse"
      for i in 0 ..< min(t1.kids.len, t2.kids.len):
        if dump(t1.kids[i]) != dump(t2.kids[i]):
          echo "  before: ", dump(t1.kids[i])
          echo "  after:  ", dump(t2.kids[i])
          break
      ok = false
    elif out1 != out2:
      echo "FAIL ", path, ": printer is not idempotent"
      ok = false
    if ok: echo "ok   ", path, " (", t1.kids.len, " top-level items)"
    else: inc failed
  except TexelError as e:
    echo "FAIL ", path, ": does not parse"
    echo render(path, src, e)
    inc failed
quit(if failed == 0: 0 else: 1)
