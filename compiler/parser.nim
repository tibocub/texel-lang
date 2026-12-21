## Parser: tokens -> AST. Blocks follow the offside rule (indentation), applied
## here and not in the lexer so that a closure body can sit inside parentheses.
import std/strutils
import ast, lexer, diag

type
  Parser = object
    toks: seq[Token]
    pos: int
    indent: int   ## column of the current block's statements
    nest: int     ## > 0 while inside ( [ { of the current block: newlines are insignificant
    depth: int    ## how deeply expressions and blocks are nested right now (limited by maxDepth)

const
  maxDepth = 200    # real code stays far below these; the checker and printer recurse once per level, and a deep input would crash them
  maxChain = 500    # `a + b + c + ...` in a row

template tk(p: Parser): Token = p.toks[p.pos]

proc fail(t: Token, msg: string, hint = "") {.noreturn.} =
  raise newErr(msg, t.lo, t.hi, hint)

proc isOp(t: Token, s: string): bool = t.kind == tkOp and t.text == s
proc isKw(t: Token, s: string): bool = t.kind == tkKw and t.text == s
proc isCloser(t: Token): bool = t.kind == tkOp and t.text in [")", "]", "}"]

proc next(p: var Parser): Token =
  result = p.toks[p.pos]
  if p.pos < p.toks.high: inc p.pos

proc peek(p: Parser, n = 1): Token = p.toks[min(p.pos + n, p.toks.high)]

proc enter(p: var Parser) =
  inc p.depth
  if p.depth > maxDepth:
    fail(p.tk, "this is nested too deeply (more than " & $maxDepth & " levels)", "split it into smaller pieces, with `let` or helper functions")
proc prevHi(p: Parser): int = (if p.pos == 0: 0 else: p.toks[p.pos - 1].hi)

proc mk(p: Parser, kind: NodeKind, lo: int, text = "", kids: seq[Node] = @[]): Node =
  newNode(kind, lo, max(lo, prevHi(p)), text, kids)

proc describe(t: Token): string =
  case t.kind
  of tkEof: "end of file"
  of tkStr: "a string"
  else: "`" & t.text & "`"

proc expectOp(p: var Parser, s: string): Token =
  if not p.tk.isOp(s): fail(p.tk, "expected `" & s & "`, found " & describe(p.tk))
  next(p)

proc expectKw(p: var Parser, s: string) =
  if not p.tk.isKw(s): fail(p.tk, "expected `" & s & "`, found " & describe(p.tk))
  discard next(p)

proc expectIdent(p: var Parser, what = "a name"): Token =
  if p.tk.kind != tkIdent: fail(p.tk, "expected " & what & ", found " & describe(p.tk))
  next(p)

proc parseExpr(p: var Parser, minPrec = 0): Node
proc parseStmt(p: var Parser): Node
proc parseType(p: var Parser): Node
proc parseBlock(p: var Parser): Node

# ---------------------------------------------------------------- operators

const infixOnly = ["|>", ".", "->", "&&", "||", "??", "?:", "==", "!=", "<=", ">=", "<",
                   ">", "<<", ">>", "/", "%", "^", "|", "..", "..=", "+%", "-%", "*%", "+|", "-|", "*|"]

proc continues(p: Parser, t: Token): bool =
  ## May operator token `t` continue the expression being parsed? Inside brackets
  ## and on the same line: always. At the start of a new line: only when it is
  ## indented deeper than the block and cannot begin a statement itself.
  if p.nest > 0 or not t.firstOnLine: return true
  # a line starting with `|` is a `match` arm, never a continuation
  t.col > p.indent and t.text != "|" and
    ((t.kind == tkOp and t.text in infixOnly) or t.isKw("as") or t.isKw("is"))

proc binInfo(t: Token): tuple[prec: int, rassoc: bool] =
  if t.isKw("as") or t.isKw("is"): return (130, false)
  if t.kind != tkOp: return (-1, false)
  case t.text
  of "|>": (10, false)
  of "?": (if t.spaceBefore: (20, true) else: (-1, false))
  of "?:": (20, true)
  of "??": (25, false)
  of "||": (30, false)
  of "&&": (40, false)
  of "..", "..=": (45, false)
  of "|": (50, false)
  of "^": (60, false)
  of "&": (70, false)
  of "==", "!=": (80, false)
  of "<", "<=", ">", ">=": (90, false)
  of "<<", ">>": (100, false)
  of "+", "-", "+%", "-%", "+|", "-|": (110, false)
  of "*", "/", "%", "*%", "*|": (120, false)
  else: (-1, false)

type OpClass = enum ocNone, ocLogic, ocCmp, ocBit, ocShift, ocArith, ocCoalesce

proc opClass(op: string): OpClass =
  case op
  of "&&", "||": ocLogic
  of "==", "!=", "<", "<=", ">", ">=": ocCmp
  of "&", "|", "^": ocBit
  of "<<", ">>": ocShift
  of "+", "-", "*", "/", "%", "+%", "-%", "*%", "+|", "-|", "*|": ocArith
  of "??": ocCoalesce
  else: ocNone

proc ambiguousMix*(parent, child: string): bool =
  ## True when C's precedence makes `a <parent> b <child> c` read differently from
  ## what most people expect. texel requires parentheses there.
  let a = opClass(parent)
  let b = opClass(child)
  if a == ocNone or b == ocNone: return false
  if a == ocLogic and b == ocLogic: return parent != child
  if a == ocCmp and b == ocCmp: return true
  if a == ocBit and b == ocBit: return parent != child
  if (a == ocCmp and b == ocBit) or (a == ocBit and b == ocCmp): return true
  if (a == ocArith and b == ocShift) or (a == ocShift and b == ocArith): return true
  if (a == ocBit and b == ocArith) or (a == ocArith and b == ocBit): return true
  if (a == ocCoalesce and b == ocLogic) or (a == ocLogic and b == ocCoalesce): return true
  false

proc opPrec*(op: string): int =
  binInfo(Token(kind: tkOp, text: op, spaceBefore: true)).prec

proc checkMix(opTok: Token, parent: string, child: Node) =
  if child.kind == nkBinary and nfGrouped notin child.flags and ambiguousMix(parent, child.text):
    fail(opTok, "`" & parent & "` mixed with `" & child.text & "` needs parentheses",
         "C's precedence rules make this easy to misread; write (…) around one side")

# ------------------------------------------------------------------ strings

proc parseHole(p: Parser, part: StrPart): Node =
  ## Parse the source of one `#{expr:spec}` hole into an nkFmt node.
  var depth = 0
  var ternary = 0
  var cut = -1
  var i = 0
  let s = part.text
  while i < s.len:
    case s[i]
    of '(', '[', '{': inc depth
    of ')', ']', '}': dec depth
    of '"':
      var j = i
      var k = j
      # skip a nested string literal
      inc k
      while k < s.len and s[k] != '"':
        if s[k] == '\\': inc k
        inc k
      i = k
    of '?':
      if depth == 0 and i > 0 and s[i - 1] == ' ' and i + 1 < s.len and s[i + 1] == ' ': inc ternary
    of ':':
      if depth == 0:
        if ternary > 0: dec ternary
        else:
          cut = i
          break
    else: discard
    inc i
  let exprSrc = if cut >= 0: s[0 ..< cut] else: s
  let spec = if cut >= 0: s[cut + 1 .. ^1] else: ""
  var sub = Parser(toks: lex(exprSrc, part.lo, sub = true), indent: 1, nest: 1, depth: p.depth)
  let e = parseExpr(sub)
  if sub.tk.kind != tkEof: fail(sub.tk, "unexpected " & describe(sub.tk) & " in interpolation")
  newNode(nkFmt, part.lo, part.lo + s.len, spec, @[e])

proc strNode(p: Parser, t: Token): Node =
  if t.parts.len == 0: return newNode(nkStr, t.lo, t.hi, t.text)
  var kids: seq[Node]
  for part in t.parts:
    if part.isExpr: kids.add parseHole(p, part)
    else: kids.add newNode(nkStr, t.lo, t.hi, part.text)
  newNode(nkInterp, t.lo, t.hi, "", kids)

# -------------------------------------------------------------------- types

proc parseType(p: var Parser): Node =
  if p.tk.isKw("fn") or (p.tk.kind == tkIdent and p.tk.text == "fnptr" and peek(p).isOp("(")):
    let kw = next(p)
    discard expectOp(p, "(")
    var kids: seq[Node]
    while not p.tk.isOp(")"):
      kids.add parseType(p)
      if p.tk.isOp(","): discard next(p) else: break
    discard expectOp(p, ")")
    if p.tk.isOp(":"):
      discard next(p)
      kids.add parseType(p)
    else: kids.add empty(prevHi(p))
    return mk(p, nkTyFn, kw.lo, kw.text, kids)
  if p.tk.isOp("("):                        # (A, B): a tuple type, the generic struct `Tuple2[A, B]`
    let open = next(p)
    var kids: seq[Node]
    while not p.tk.isOp(")"):
      kids.add parseType(p)
      if p.tk.isOp(","): discard next(p) else: break
    discard expectOp(p, ")")
    if kids.len < 2: fail(open, "a tuple type has at least two members: `(A, B)`")
    return mk(p, nkTyGeneric, open.lo, "", @[newNode(nkName, open.lo, open.hi, "Tuple" & $kids.len)] & kids)
  let first = expectIdent(p, "a type")
  var ty = newNode(nkName, first.lo, first.hi, first.text)
  while p.tk.isOp(".") and peek(p).kind == tkIdent:
    discard next(p)
    let f = next(p)
    ty = newNode(nkField, first.lo, f.hi, f.text, @[ty])
  if p.tk.isOp("[") and not p.tk.spaceBefore:
    discard next(p)
    var args = @[ty]
    while true:
      args.add parseType(p)
      if p.tk.isOp(","): discard next(p) else: break
    discard expectOp(p, "]")
    ty = mk(p, nkTyGeneric, first.lo, "", args)
  while true:
    if p.tk.isOp("*") and not p.tk.spaceBefore:
      discard next(p)
      ty = mk(p, nkTyPtr, first.lo, "", @[ty])
    elif p.tk.isOp("?") and not p.tk.spaceBefore:
      discard next(p)
      ty = mk(p, nkTyNullable, first.lo, "", @[ty])
    else: break
  ty

# -------------------------------------------------------------- expressions

proc parseParams(p: var Parser): Node =
  let open = expectOp(p, "(")
  inc p.nest
  var kids: seq[Node]
  while not p.tk.isOp(")"):
    let isVar = p.tk.isKw("var")
    if isVar: discard next(p)
    # `ref` is a word only here, before a parameter name: `ref p: Big` (a variable called `ref` is still fine)
    let isRef = not isVar and p.tk.kind == tkIdent and p.tk.text == "ref" and p.toks[p.pos + 1].kind == tkIdent
    if isRef: discard next(p)
    let name = expectIdent(p, "a parameter name")
    var ty = empty(name.hi)
    var def = empty(name.hi)
    if p.tk.isOp(":"):
      discard next(p)
      ty = parseType(p)
    if p.tk.isOp("="):
      discard next(p)
      def = parseExpr(p)
    let param = mk(p, nkParam, name.lo, name.text, @[ty, def])
    if isVar: param.flags.incl nfVar
    if isRef: param.flags.incl nfRef
    kids.add param
    if p.tk.isOp(","): discard next(p) else: break
  discard expectOp(p, ")")
  dec p.nest
  mk(p, nkParams, open.lo, "", kids)

proc parseBody(p: var Parser): Node =
  ## Body of a construct that takes either an inline expression or an indented block.
  if p.tk.firstOnLine and p.tk.col > p.toks[p.pos - 1].indent: parseBlock(p)
  else: parseExpr(p)

proc parseArgs(p: var Parser, callee: Node): Node =
  discard next(p)  # (
  inc p.nest
  var kids = @[callee]
  while not p.tk.isOp(")"):
    if p.tk.kind == tkEof: fail(p.tk, "unclosed `(`")
    if p.tk.kind == tkIdent and peek(p).isOp(":") and not peek(p).spaceBefore:
      let name = next(p)
      discard next(p)
      let v = parseExpr(p)
      kids.add newNode(nkNamedArg, name.lo, v.hi, name.text, @[v])
    else:
      kids.add parseExpr(p)
    if p.tk.isOp(","): discard next(p) else: break
  discard expectOp(p, ")")
  dec p.nest
  mk(p, nkCall, callee.lo, "", kids)

proc parseIf(p: var Parser): Node =
  let kw = next(p)
  let cond = parseExpr(p)
  let then = parseBlock(p)
  var els = empty(prevHi(p))
  if p.tk.isKw("else") and p.tk.firstOnLine and p.tk.col == kw.indent:
    discard next(p)
    if p.tk.isKw("if") and not p.tk.firstOnLine: els = parseIf(p)   # `else if`, not an `if` on the next line
    else: els = parseBlock(p)
  mk(p, nkIf, kw.lo, "", @[cond, then, els])

proc parseMatch(p: var Parser): Node =
  let kw = next(p)
  let scrut = parseExpr(p)
  var kids = @[scrut]
  let hdr = p.toks[p.pos - 1].indent
  if not (p.tk.firstOnLine and p.tk.col > hdr): fail(p.tk, "expected `| pattern => ...` arms on the next lines")
  let savedIndent = p.indent
  let savedNest = p.nest
  p.indent = p.tk.col
  p.nest = 0
  while p.tk.isOp("|") and p.tk.firstOnLine and p.tk.col == p.indent:
    let bar = next(p)
    let pat = parseExpr(p)
    discard expectOp(p, "=>")
    let body = parseBody(p)
    kids.add newNode(nkArm, bar.lo, body.hi, "", @[pat, empty(pat.hi), body])
  p.indent = savedIndent
  p.nest = savedNest
  if kids.len == 1: fail(p.tk, "`match` needs at least one `| pattern => ...` arm")
  mk(p, nkMatch, kw.lo, "", kids)

proc parseLambda(p: var Parser): Node =
  let kw = next(p)  # fn
  let params = parseParams(p)
  let body = parseBody(p)
  mk(p, nkLambda, kw.lo, "", @[params, body])

proc parsePrimary(p: var Parser): Node =
  let t = p.tk
  case t.kind
  of tkInt:
    discard next(p)
    return newNode(nkInt, t.lo, t.hi, t.text)
  of tkFloat:
    discard next(p)
    return newNode(nkFloat, t.lo, t.hi, t.text)
  of tkStr:
    discard next(p)
    return strNode(p, t)
  of tkCStr:
    discard next(p)
    return newNode(nkCStr, t.lo, t.hi, t.text)
  of tkChar:
    discard next(p)
    result = newNode(nkChar, t.lo, t.hi, t.text)
    if t.wide: result.flags.incl nfWide
    return
  of tkIdent:
    discard next(p)
    return newNode(nkName, t.lo, t.hi, t.text)
  of tkKw:
    case t.text
    of "true", "false":
      discard next(p)
      return newNode(nkBool, t.lo, t.hi, t.text)
    of "NULL":
      discard next(p)
      return newNode(nkNull, t.lo, t.hi)
    of "fn": return parseLambda(p)
    of "if": return parseIf(p)
    of "match": return parseMatch(p)
    of "unsafe":
      discard next(p)
      let body = parseBody(p)
      return mk(p, nkUnsafe, t.lo, "", @[body])
    of "comp":
      discard next(p)
      let e = parseExpr(p)
      return mk(p, nkComp, t.lo, "", @[e])
    of "quote":
      discard next(p)
      let body = parseBody(p)
      return mk(p, nkQuote, t.lo, "", @[body])
    of "return":
      discard next(p)
      var v = empty(t.hi)
      if not p.tk.firstOnLine and p.tk.kind != tkEof and not p.tk.isCloser and not p.tk.isOp(","):
        v = parseExpr(p)
      return mk(p, nkReturn, t.lo, "", @[v])
    of "break":
      discard next(p)
      return mk(p, nkBreak, t.lo)
    of "continue":
      discard next(p)
      return mk(p, nkContinue, t.lo)
    else: discard
  of tkOp:
    case t.text
    of "(":
      discard next(p)
      inc p.nest
      if p.tk.isOp(")"):
        discard next(p)
        dec p.nest
        return mk(p, nkTuple, t.lo)
      let e = parseExpr(p)
      if p.tk.isOp(","):                      # (a, b): a tuple
        var items = @[e]
        while p.tk.isOp(","):
          discard next(p)
          if p.tk.isOp(")"): break
          items.add parseExpr(p)
        discard expectOp(p, ")")
        dec p.nest
        return mk(p, nkTuple, t.lo, "", items)
      discard expectOp(p, ")")
      dec p.nest
      e.flags.incl nfGrouped
      return e
    of "[":
      discard next(p)
      inc p.nest
      var items: seq[Node]
      while not p.tk.isOp("]"):
        items.add parseExpr(p)
        if p.tk.isOp(","): discard next(p) else: break
      discard expectOp(p, "]")
      dec p.nest
      return mk(p, nkArray, t.lo, "", items)
    of "{":
      discard next(p)
      inc p.nest
      var pairs: seq[Node]
      while not p.tk.isOp("}"):
        let k = parseExpr(p)
        discard expectOp(p, ":")
        let v = parseExpr(p)
        pairs.add newNode(nkPair, k.lo, v.hi, "", @[k, v])
        if p.tk.isOp(","): discard next(p) else: break
      discard expectOp(p, "}")
      dec p.nest
      return mk(p, nkMap, t.lo, "", pairs)
    else: discard
  of tkEof: discard
  fail(t, "expected an expression, found " & describe(t))

proc parsePostfix(p: var Parser, base: Node): Node =
  result = base
  while true:
    let t = p.tk
    if t.kind != tkOp: break
    case t.text
    of "(":
      if t.firstOnLine and p.nest == 0: break
      result = parseArgs(p, result)
    of "[":
      if t.spaceBefore or (t.firstOnLine and p.nest == 0): break
      discard next(p)
      inc p.nest
      var idxs = @[result]
      idxs.add parseExpr(p)
      while p.tk.isOp(","):         # `Pair[int, str]`: several arguments name a generic type
        discard next(p)
        idxs.add parseExpr(p)
      discard expectOp(p, "]")
      dec p.nest
      result = mk(p, nkIndex, result.lo, "", idxs)
    of ".", "->":
      if not continues(p, t): break
      discard next(p)
      let f = p.tk
      if f.kind notin {tkIdent, tkKw, tkInt}: fail(f, "expected a field name after `" & t.text & "`")
      discard next(p)
      # `t.0` is the first member of a tuple: the field `_0`
      result = mk(p, (if t.text == ".": nkField else: nkArrow), result.lo, (if f.kind == tkInt: "_" & f.text else: f.text), @[result])
    of "?":
      if t.spaceBefore: break
      discard next(p)
      result = mk(p, nkPropagate, result.lo, "", @[result])
    else: break

proc parseUnary(p: var Parser): Node =
  let t = p.tk
  if t.kind == tkOp:
    case t.text
    of "!", "~", "-", "+", "*", "&", "...":      # `...xs` spreads inside an array or struct literal
      discard next(p)
      enter(p)
      let operand = parseUnary(p)
      dec p.depth
      return mk(p, nkUnary, t.lo, t.text, @[operand])
    of "$":
      discard next(p)
      let n = p.tk
      if n.spaceBefore: fail(n, "`$` must touch the name or `(` it splices")
      if n.kind == tkIdent:
        discard next(p)
        return mk(p, nkUnquote, t.lo, "", @[newNode(nkName, n.lo, n.hi, n.text)])
      if n.isOp("("):
        discard next(p)
        inc p.nest
        let e = parseExpr(p)
        discard expectOp(p, ")")
        dec p.nest
        return mk(p, nkUnquote, t.lo, "", @[e])
      fail(n, "expected a name or `(` after `$`")
    else: discard
  parsePostfix(p, parsePrimary(p))

proc parseExpr(p: var Parser, minPrec = 0): Node =
  enter(p)
  var left = parseUnary(p)
  var chain = 0
  while true:
    let t = p.tk
    let (prec, rassoc) = binInfo(t)
    if prec < 0 or prec < minPrec or not continues(p, t): break
    discard next(p)
    inc chain
    if chain > maxChain: fail(t, "this chain of operators is too long (more than " & $maxChain & " in a row)", "build it in steps, or put the pieces in an array")
    if t.isKw("as") or t.isKw("is"):
      let ty = parseType(p)
      left = mk(p, (if t.isKw("as"): nkCast else: nkIs), left.lo, "", @[left, ty])
    elif t.text == "?":
      let mid = parseExpr(p)
      discard expectOp(p, ":")
      let els = parseExpr(p, 20)
      left = mk(p, nkTernary, left.lo, "", @[left, mid, els])
    elif t.text in ["..", "..="]:
      let rhs = parseExpr(p, prec + 1)
      left = mk(p, nkRange, left.lo, t.text, @[left, rhs])
    else:
      let rhs = parseExpr(p, (if rassoc: prec else: prec + 1))
      checkMix(t, t.text, left)
      checkMix(t, t.text, rhs)
      left = mk(p, nkBinary, left.lo, t.text, @[left, rhs])
  dec p.depth
  left

# --------------------------------------------------------------- statements

proc parseBlockOf(p: var Parser, item: proc(p: var Parser): Node {.nimcall.}): seq[Node] =
  ## Items of an indented block that must start on a new, deeper line.
  var hdr = p.toks[p.pos - 1].indent
  if p.nest == 0: hdr = min(hdr, p.indent)     # a header that continues on deeper lines (an array over several lines) is still one statement
  let t = p.tk
  if not (t.firstOnLine and t.col > hdr):
    fail(t, "expected an indented block", "indent the next line by two spaces")
  let savedIndent = p.indent
  let savedNest = p.nest
  p.indent = t.col
  p.nest = 0
  while true:
    result.add item(p)
    let n = p.tk
    if n.kind == tkEof or n.isCloser or n.isOp(","): break
    if n.firstOnLine:
      if n.col == p.indent: continue
      elif n.col < p.indent: break
      else: fail(n, "unexpected indent")
    else:
      fail(n, "unexpected " & describe(n), "a statement ends at the end of its line")
  p.indent = savedIndent
  p.nest = savedNest

proc parseBlock(p: var Parser): Node =
  let lo = p.tk.lo
  enter(p)
  let stmts = parseBlockOf(p, parseStmt)
  dec p.depth
  mk(p, nkBlock, lo, "", stmts)

proc parseLet(p: var Parser): Node =
  let kw = next(p)
  var target: Node
  if p.tk.isOp("$"):                        # `let $name = ...` in quoted code: the name is spliced in
    target = parseUnary(p)
  elif p.tk.isOp("("):                      # `let (a, b) = pair`
    let open = next(p)
    var names: seq[Node]
    while not p.tk.isOp(")"):
      let n = expectIdent(p)
      names.add newNode(nkName, n.lo, n.hi, n.text)
      if p.tk.isOp(","): discard next(p) else: break
    discard expectOp(p, ")")
    if names.len < 2: fail(open, "a tuple pattern has at least two names: `let (a, b) = ...`")
    target = newNode(nkTuple, open.lo, prevHi(p), "", names)
  else:
    let n = expectIdent(p)
    target = newNode(nkName, n.lo, n.hi, n.text)
  var ty = empty(target.hi)
  var init = empty(target.hi)
  if p.tk.isOp(":"):
    discard next(p)
    ty = parseType(p)
  if p.tk.isOp("="):
    discard next(p)
    init = parseExpr(p)
  let kind = case kw.text
    of "let": nkLet
    of "var": nkVar
    else: nkConst
  mk(p, kind, kw.lo, "", @[target, ty, init])

proc parseTypeParams(p: var Parser): seq[string] =
  ## Optional `[T, E]` right after a declaration's name.
  if p.tk.isOp("[") and not p.tk.spaceBefore:
    discard next(p)
    while not p.tk.isOp("]"):
      result.add expectIdent(p, "a type parameter name").text
      if p.tk.isOp(","): discard next(p) else: break
    discard expectOp(p, "]")

proc parseFnDecl(p: var Parser, bare = false): Node =
  ## `bare`: an interface method, which may have no body
  let kw = next(p)
  # `fn +(a: Vec2, b: Vec2): Vec2` defines an operator for your own types
  let name = (if p.tk.kind == tkOp and p.tk.text in ["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "==", "!=", "<", "<=", ">", ">=", "~"] and
                 peek(p).isOp("("): next(p)
              else: expectIdent(p, "a function name"))
  let tps = parseTypeParams(p)
  let params = parseParams(p)
  var ret = empty(prevHi(p))
  if p.tk.isOp(":"):
    discard next(p)
    ret = parseType(p)
  var body = empty(prevHi(p))
  if p.tk.isOp("="):
    discard next(p)
    body = parseExpr(p)
  elif p.tk.firstOnLine and p.tk.col > kw.indent:
    body = parseBlock(p)
  elif not bare:
    fail(p.tk, "function `" & name.text & "` has no body",
         "write `= expression` or an indented block")
  result = mk(p, nkFn, kw.lo, name.text, @[params, ret, body])
  result.tparams = tps

proc parseMember(p: var Parser): Node

proc parseInterfaceMember(p: var Parser): Node =
  if not p.tk.isKw("fn"): fail(p.tk, "an interface holds only method signatures", "write `fn name(self, ...): Type`")
  parseFnDecl(p, bare = true)

proc parseTypeDecl(p: var Parser): Node =
  let kw = next(p)
  let name = expectIdent(p, "a type name")
  let tps = parseTypeParams(p)
  var super = empty(name.hi)
  if p.tk.isOp("<"):
    discard next(p)
    var bases: seq[Node]
    while true:
      let s = expectIdent(p, "a base class or interface")
      bases.add newNode(nkName, s.lo, s.hi, s.text)
      if p.tk.isOp(","): discard next(p) else: break
    super = if bases.len == 1: bases[0] else: newNode(nkTuple, bases[0].lo, bases[^1].hi, "", bases)
  var kids = @[super]
  if p.tk.firstOnLine and p.tk.col > kw.indent:
    kids.add parseBlockOf(p, (if kw.text == "interface": parseInterfaceMember else: parseMember))
  result = mk(p, (case kw.text
                  of "struct": nkStruct
                  of "interface": nkInterface
                  else: nkClass), kw.lo, name.text, kids)
  result.tparams = tps

proc parseVariant(p: var Parser): Node =
  let name = expectIdent(p, "a variant name")
  var fields = empty(name.hi)
  if p.tk.isOp("(") and not p.tk.spaceBefore: fields = parseParams(p)
  mk(p, nkVariant, name.lo, name.text, @[fields])

proc parseEnumDecl(p: var Parser, flags = false): Node =
  let kw = next(p)
  let name = expectIdent(p, "an enum name")
  let tps = parseTypeParams(p)
  if not (p.tk.firstOnLine and p.tk.col > kw.indent):
    fail(p.tk, "enum `" & name.text & "` needs its variants on the following indented lines")
  result = mk(p, nkEnum, kw.lo, name.text, parseBlockOf(p, parseVariant))
  result.tparams = tps
  if flags: result.flags.incl nfFlags

proc parseAttrs(p: var Parser, decl: proc(p: var Parser): Node {.nimcall.}): Node =
  let lo = p.tk.lo
  var kids: seq[Node]
  while p.tk.isOp("@"):
    let at = next(p)
    let negated = p.tk.isOp("!") and not p.tk.spaceBefore      # `@!windows`
    if negated: discard next(p)
    var name = expectIdent(p, "an attribute name")
    if negated: name.text = "!" & name.text
    var args: seq[Node]
    if p.tk.isOp("(") and not p.tk.spaceBefore:
      discard next(p)
      inc p.nest
      while not p.tk.isOp(")"):
        args.add parseExpr(p)
        if p.tk.isOp(","): discard next(p) else: break
      discard expectOp(p, ")")
      dec p.nest
    kids.add mk(p, nkAttr, at.lo, name.text, args)
  kids.add decl(p)
  mk(p, nkAnnotated, lo, "", kids)

proc parseMember(p: var Parser): Node =
  if p.tk.isOp("@"): return parseAttrs(p, parseMember)
  if p.tk.isKw("fn"): return parseFnDecl(p)
  if p.tk.kind == tkIdent and peek(p).isOp(":"):
    let name = next(p)
    discard next(p)
    let ty = parseType(p)
    var def = empty(prevHi(p))
    if p.tk.isOp("="):
      discard next(p)
      def = parseExpr(p)
    return mk(p, nkFieldDecl, name.lo, name.text, @[ty, def])
  fail(p.tk, "expected a field (`name: Type`) or a `fn`, found " & describe(p.tk))

proc parseImport(p: var Parser): Node =
  let kw = next(p)
  var node: Node
  if p.tk.kind == tkIdent and p.tk.text == "c" and peek(p).kind == tkStr:
    discard next(p)
    let h = next(p)
    node = newNode(nkImportC, kw.lo, h.hi, h.text)
  else:
    var path = expectIdent(p, "a module name").text
    while p.tk.isOp("/"):
      discard next(p)
      path.add "/" & expectIdent(p, "a module name").text
    node = newNode(nkImport, kw.lo, prevHi(p), path)
  var alias = empty(prevHi(p))
  if p.tk.isKw("as"):
    discard next(p)
    let a = expectIdent(p, "an alias")
    alias = newNode(nkName, a.lo, a.hi, a.text)
  node.kids = @[alias]
  node.hi = prevHi(p)
  node

proc isCommandStart(p: Parser): bool =
  ## `name arg` with no parentheses: a call written as a command (`test "x"`, `unless c`).
  let t = p.tk
  let n = peek(p)
  if t.kind != tkIdent or n.firstOnLine or n.kind == tkEof: return false
  case n.kind
  of tkIdent, tkInt, tkFloat, tkStr, tkCStr, tkChar: true
  of tkKw: n.text in ["true", "false", "NULL", "fn"]
  of tkOp: n.text == "$" and n.spaceBefore
  else: false

proc parseExprStmt(p: var Parser): Node =
  let startTok = p.tk
  var e: Node
  if isCommandStart(p):
    let name = next(p)
    var kids = @[newNode(nkName, name.lo, name.hi, name.text)]
    while true:
      kids.add parseExpr(p)
      if p.tk.isOp(","): discard next(p) else: break
    e = mk(p, nkCall, name.lo, "", kids)
  else:
    e = parseExpr(p)
  if p.tk.kind == tkOp and not p.tk.firstOnLine and
     p.tk.text in ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", "+%=", "-%=", "*%=", "+|=", "-|=", "*|="]:
    let op = next(p)
    let rhs = parseExpr(p)
    e = mk(p, nkAssign, e.lo, op.text, @[e, rhs])
  elif e.kind == nkCall and p.tk.firstOnLine and p.tk.col > startTok.indent and
       not (p.tk.kind == tkOp and p.tk.text in infixOnly):
    e.kids.add parseBlock(p)
    e.hi = prevHi(p)
  e

proc parseStmt(p: var Parser): Node =
  let t = p.tk
  if t.isOp("@"): return parseAttrs(p, parseStmt)
  # `flags Perm` + indented names: a word only here (a variable called `flags` is still fine)
  if t.kind == tkIdent and t.text == "flags" and peek(p).kind == tkIdent and p.toks[p.pos + 2].firstOnLine and p.toks[p.pos + 2].col > t.indent:
    return parseEnumDecl(p, flags = true)
  if t.kind == tkKw:
    case t.text
    of "let", "var", "const": return parseLet(p)
    of "fn":
      if peek(p).kind == tkIdent or (peek(p).kind == tkOp and not peek(p).isOp("(")): return parseFnDecl(p)   # `fn +(a, b)` is an operator
    of "struct", "class", "interface": return parseTypeDecl(p)
    of "enum": return parseEnumDecl(p)
    of "macro":
      discard next(p)
      let name = expectIdent(p, "a macro name")
      let params = parseParams(p)
      let body = parseBlock(p)
      return mk(p, nkMacro, t.lo, name.text, @[params, body])
    of "import": return parseImport(p)
    of "do":                       # a scope of its own: `do` and an indented block
      discard next(p)
      return parseBlock(p)
    of "while":
      discard next(p)
      let cond = parseExpr(p)
      let body = parseBlock(p)
      return mk(p, nkWhile, t.lo, "", @[cond, body])
    of "for":
      discard next(p)
      var names = @[expectIdent(p)]
      while p.tk.isOp(","):
        discard next(p)
        names.add expectIdent(p)
      expectKw(p, "in")
      let iter = parseExpr(p)
      let body = parseBlock(p)
      let pat =
        if names.len == 1: newNode(nkName, names[0].lo, names[0].hi, names[0].text)
        else:
          var ns: seq[Node]
          for n in names: ns.add newNode(nkName, n.lo, n.hi, n.text)
          newNode(nkTuple, names[0].lo, names[^1].hi, "", ns)
      return mk(p, nkFor, t.lo, "", @[pat, iter, body])
    of "defer":
      discard next(p)
      let e = parseExpr(p)
      return mk(p, nkDefer, t.lo, "", @[e])
    else: discard
  parseExprStmt(p)

proc parseModule*(src: string): Node =
  ## Parse a whole file. Raises TexelError with a span on the first problem.
  var p = Parser(toks: lex(src), indent: 1, nest: 0)
  var stmts: seq[Node]
  while p.tk.kind != tkEof:
    if not (p.tk.firstOnLine and p.tk.col == 1):
      fail(p.tk, "unexpected " & describe(p.tk) & " at the top level",
           (if p.tk.firstOnLine: "unexpected indent" else: "a statement ends at the end of its line"))
    stmts.add parseStmt(p)
  newNode(nkBlock, 0, src.len, "", stmts)
