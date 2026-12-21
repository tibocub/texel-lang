## Printer: AST -> canonical source. Total on purpose: any tree a macro builds
## must print as valid, readable code (this is what `expand` and diagnostics show).
## It re-derives parentheses from precedence and the operator-mix rule, so the
## `nfGrouped` flag is not needed here.
import std/[strutils, sequtils]
import ast, parser

type W = object
  s: string
  ind: int

proc nl(w: var W) = w.s.add "\n" & " ".repeat(w.ind)
proc put(w: var W, t: string) = w.s.add t

proc precOf(n: Node): int =
  case n.kind
  of nkBinary: opPrec(n.text)
  of nkTernary: 20
  of nkRange: 45
  of nkCast, nkIs: 130
  of nkUnary, nkUnquote: 140
  of nkCall, nkIndex, nkField, nkArrow, nkPropagate: 150
  of nkAssign, nkLambda, nkIf, nkMatch, nkUnsafe, nkComp, nkQuote, nkReturn,
     nkBreak, nkContinue: 0
  else: 200

proc pExpr(w: var W, n: Node, minPrec = 0)
proc pStmt(w: var W, n: Node)

proc pBlock(w: var W, n: Node) =
  ## Statements of an nkBlock, one per line, indented one level.
  w.ind += 2
  for s in n.kids:
    w.nl
    pStmt(w, s)
  w.ind -= 2

proc pBody(w: var W, n: Node) =
  ## A body that is either a block (own lines) or one inline expression.
  if n.kind == nkBlock: pBlock(w, n)
  else:
    w.put " "
    pExpr(w, n)

proc tparamText(n: Node): string =
  if n.tparams.len > 0: "[" & n.tparams.join(", ") & "]" else: ""

proc pParams(w: var W, n: Node) =
  w.put "("
  for i, p in n.kids:
    if i > 0: w.put ", "
    if nfVar in p.flags: w.put "var "
    if nfRef in p.flags: w.put "ref "
    w.put p.text
    if p.kids[0].kind != nkEmpty:
      w.put ": "
      pExpr(w, p.kids[0])
    if p.kids[1].kind != nkEmpty:
      w.put " = "
      pExpr(w, p.kids[1])
  w.put ")"

proc pOperand(w: var W, n: Node, minPrec: int, parentOp = "") =
  ## An operand, parenthesized when precedence or the operator-mix rule needs it.
  if precOf(n) < minPrec or
     (parentOp.len > 0 and n.kind == nkBinary and ambiguousMix(parentOp, n.text)):
    w.put "("
    pExpr(w, n)
    w.put ")"
  else: pExpr(w, n, minPrec)

proc pExpr(w: var W, n: Node, minPrec = 0) =
  case n.kind
  of nkEmpty: discard
  of nkName, nkInt, nkFloat, nkBool: w.put n.text
  of nkNull: w.put "NULL"
  of nkStr: w.put "\"" & escapeStr(n.text) & "\""
  of nkCStr: w.put "c\"" & escapeStr(n.text) & "\""
  of nkChar: w.put (if nfWide in n.flags: "U" else: "") & "'" & escapeStr(n.text, '\'') & "'"
  of nkInterp:
    w.put "\""
    for k in n.kids:
      if k.kind == nkStr: w.put escapeStr(k.text)
      else:
        w.put "#{"
        pExpr(w, k.kids[0])
        if k.text.len > 0: w.put ":" & k.text
        w.put "}"
    w.put "\""
  of nkFmt: pExpr(w, n.kids[0])
  of nkBinary:
    let p = opPrec(n.text)
    let rassoc = n.text == "?:"
    if n.text == "|>" or n.text in ["??", "?:"] or true:
      pOperand(w, n.kids[0], (if rassoc: p + 1 else: p), n.text)
      w.put " " & n.text & " "
      pOperand(w, n.kids[1], (if rassoc: p else: p + 1), n.text)
  of nkUnary:
    w.put n.text
    let k = n.kids[0]
    # `&&x` and `**` would lex differently: keep operators apart
    if k.kind == nkUnary and k.text == n.text and n.text in ["&", "*", "-", "+"]:
      w.put "("
      pExpr(w, k)
      w.put ")"
    else: pOperand(w, k, 140)
  of nkAssign:
    pExpr(w, n.kids[0])
    w.put " " & n.text & " "
    pExpr(w, n.kids[1])
  of nkTernary:
    pOperand(w, n.kids[0], 21)
    w.put " ? "
    pExpr(w, n.kids[1])
    w.put " : "
    pOperand(w, n.kids[2], 20)
  of nkCast, nkIs:
    pOperand(w, n.kids[0], 130)
    w.put (if n.kind == nkCast: " as " else: " is ")
    pExpr(w, n.kids[1])
  of nkRange:
    pOperand(w, n.kids[0], 46)
    w.put n.text
    pOperand(w, n.kids[1], 46)
  of nkPropagate:
    pOperand(w, n.kids[0], 150)
    w.put "?"
  of nkCall:
    pOperand(w, n.kids[0], 150)
    w.put "("
    var first = true
    var blockArg: Node = nil
    for i in 1 ..< n.kids.len:
      let a = n.kids[i]
      if i == n.kids.high and a.kind == nkBlock:
        blockArg = a
        break
      if not first: w.put ", "
      first = false
      pExpr(w, a)
    w.put ")"
    if blockArg != nil: pBlock(w, blockArg)
  of nkNamedArg:
    w.put n.text & ": "
    pExpr(w, n.kids[0])
  of nkIndex:
    pOperand(w, n.kids[0], 150)
    w.put "["
    for i in 1 ..< n.kids.len:
      if i > 1: w.put ", "
      pExpr(w, n.kids[i])
    w.put "]"
  of nkField:
    pOperand(w, n.kids[0], 150)
    w.put "." & (if n.text.len > 1 and n.text[0] == '_' and n.text[1].isDigit: n.text[1 .. ^1] else: n.text)   # t._0 is written t.0
  of nkArrow:
    pOperand(w, n.kids[0], 150)
    w.put "->" & n.text
  of nkArray:
    w.put "["
    for i, k in n.kids:
      if i > 0: w.put ", "
      pExpr(w, k)
    w.put "]"
  of nkMap:
    w.put "{"
    for i, k in n.kids:
      if i > 0: w.put ", "
      pExpr(w, k.kids[0])
      w.put ": "
      pExpr(w, k.kids[1])
    w.put "}"
  of nkPair: pExpr(w, n.kids[0])
  of nkTuple:
    w.put "("
    for i, k in n.kids:
      if i > 0: w.put ", "
      pExpr(w, k)
    w.put ")"
  of nkLambda:
    w.put "fn"
    pParams(w, n.kids[0])
    pBody(w, n.kids[1])
  of nkQuote:
    w.put "quote"
    pBody(w, n.kids[0])
  of nkUnquote:
    w.put "$"
    if n.kids[0].kind == nkName: w.put n.kids[0].text
    else:
      w.put "("
      pExpr(w, n.kids[0])
      w.put ")"
  of nkTyPtr:
    pExpr(w, n.kids[0])
    w.put "*"
  of nkTyFn:
    w.put (if n.text == "fnptr": "fnptr(" else: "fn(")
    for i in 0 ..< n.kids.high:
      if i > 0: w.put ", "
      pExpr(w, n.kids[i])
    w.put ")"
    if n.kids[^1].kind != nkEmpty:
      w.put ": "
      pExpr(w, n.kids[^1])
  of nkTyNullable:
    pExpr(w, n.kids[0])
    w.put "?"
  of nkTyGeneric:
    pExpr(w, n.kids[0])
    w.put "["
    for i in 1 ..< n.kids.len:
      if i > 1: w.put ", "
      pExpr(w, n.kids[i])
    w.put "]"
  of nkIf:
    w.put "if "
    pExpr(w, n.kids[0])
    pBlock(w, n.kids[1])
    if n.kids[2].kind != nkEmpty:
      w.nl
      w.put "else"
      if n.kids[2].kind == nkIf:
        w.put " "
        pExpr(w, n.kids[2])
      else: pBlock(w, n.kids[2])
  of nkMatch:
    w.put "match "
    pExpr(w, n.kids[0])
    w.ind += 2
    for i in 1 ..< n.kids.len:
      let arm = n.kids[i]
      w.nl
      w.put "| "
      pExpr(w, arm.kids[0])
      w.put " =>"
      pBody(w, arm.kids[2])
    w.ind -= 2
  of nkUnsafe:
    w.put "unsafe"
    pBody(w, n.kids[0])
  of nkComp:
    w.put "comp "
    pExpr(w, n.kids[0])
  of nkReturn:
    w.put "return"
    if n.kids[0].kind != nkEmpty:
      w.put " "
      pExpr(w, n.kids[0])
  of nkBreak: w.put "break"
  of nkContinue: w.put "continue"
  of nkBlock: pBlock(w, n)
  else: pStmt(w, n)

proc pAttrArgs(w: var W, a: Node) =
  w.put "@" & a.text
  if a.kids.len > 0:
    w.put "("
    for i, k in a.kids:
      if i > 0: w.put ", "
      pExpr(w, k)
    w.put ")"

proc pStmt(w: var W, n: Node) =
  case n.kind
  of nkBlock:                       # a scope of its own inside a block
    w.put "do"
    pBlock(w, n)
  of nkLet, nkVar, nkConst:
    w.put (case n.kind
           of nkLet: "let "
           of nkVar: "var "
           else: "const ") & (if n.kids[0].kind == nkTuple: "(" & n.kids[0].kids.mapIt(it.text).join(", ") & ")" else: n.kids[0].text)
    if n.kids[1].kind != nkEmpty:
      w.put ": "
      pExpr(w, n.kids[1])
    if n.kids[2].kind != nkEmpty:
      w.put " = "
      pExpr(w, n.kids[2])
  of nkWhile:
    w.put "while "
    pExpr(w, n.kids[0])
    pBlock(w, n.kids[1])
  of nkFor:
    w.put "for "
    if n.kids[0].kind == nkTuple:
      for i, k in n.kids[0].kids:
        if i > 0: w.put ", "
        w.put k.text
    else: w.put n.kids[0].text
    w.put " in "
    pExpr(w, n.kids[1])
    pBlock(w, n.kids[2])
  of nkDefer:
    w.put "defer "
    pExpr(w, n.kids[0])
  of nkFn:
    w.put "fn " & n.text & tparamText(n)
    pParams(w, n.kids[0])
    if n.kids[1].kind != nkEmpty:
      w.put ": "
      pExpr(w, n.kids[1])
    let body = n.kids[2]
    if body.kind == nkBlock: pBlock(w, body)
    elif body.kind != nkEmpty:
      w.put " = "
      pExpr(w, body)
  of nkEnum:
    w.put (if nfFlags in n.flags: "flags " else: "enum ") & n.text & tparamText(n)
    w.ind += 2
    for v in n.kids:
      w.nl
      w.put v.text
      if v.kids[0].kind != nkEmpty: pParams(w, v.kids[0])
    w.ind -= 2
  of nkStruct, nkClass, nkInterface:
    w.put (case n.kind
           of nkStruct: "struct "
           of nkInterface: "interface "
           else: "class ") & n.text & tparamText(n)
    if n.kids[0].kind == nkTuple: w.put " < " & n.kids[0].kids.mapIt(it.text).join(", ")
    elif n.kids[0].kind != nkEmpty: w.put " < " & n.kids[0].text
    w.ind += 2
    for i in 1 ..< n.kids.len:
      w.nl
      pStmt(w, n.kids[i])
    w.ind -= 2
  of nkFieldDecl:
    w.put n.text & ": "
    pExpr(w, n.kids[0])
    if n.kids[1].kind != nkEmpty:
      w.put " = "
      pExpr(w, n.kids[1])
  of nkMacro:
    w.put "macro " & n.text
    pParams(w, n.kids[0])
    pBlock(w, n.kids[1])
  of nkAnnotated:
    for i in 0 ..< n.kids.high:
      pAttrArgs(w, n.kids[i])
      w.nl
    pStmt(w, n.kids[^1])
  of nkImport:
    w.put "import " & n.text
    if n.kids[0].kind != nkEmpty: w.put " as " & n.kids[0].text
  of nkImportC:
    w.put "import c \"" & escapeStr(n.text) & "\""
    if n.kids[0].kind != nkEmpty: w.put " as " & n.kids[0].text
  else: pExpr(w, n)

proc printNode*(n: Node): string =
  var w = W()
  if n.kind == nkBlock:
    for i, s in n.kids:
      if i > 0: w.s.add "\n"
      pStmt(w, s)
      w.s.add "\n"
  else: pStmt(w, n)
  w.s
