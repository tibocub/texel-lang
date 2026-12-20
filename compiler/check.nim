## Front end, second half: type checking and lowering from the AST to the core IR.
## One pass. Everything that is an expression in the language (`if`, ternary,
## blocks, `&&` with side effects) is lowered here into statements plus pure
## expressions, so that no backend has to know about it.
import std/[tables, strutils, unicode]
import ast, diag, ir

type
  VarInfo = object
    ty: Ty
    mut: bool
  Sig = object
    params: seq[Param]
    ret: Ty
  Ctx = ref object
    file: string
    lineStarts: seq[int]
    target: Target
    funcs: Table[string, Sig]
    scopes: seq[Table[string, VarInfo]]
    outp: seq[IStmt]          ## statements being built
    retTy: Ty
    tmpN: int
    loops: int

proc bad(n: Node, msg: string, hint = "") {.noreturn.} =
  raise newErr(msg, n.lo, n.hi, hint)

proc unsupported(n: Node, what: string) {.noreturn.} =
  bad(n, what & " is not supported by the compiler yet")

proc lineAt(c: Ctx, pos: int): int =
  var lo = 0
  var hi = c.lineStarts.high
  while lo < hi:
    let mid = (lo + hi + 1) div 2
    if c.lineStarts[mid] <= pos: lo = mid else: hi = mid - 1
  lo + 1

proc locOf(c: Ctx, n: Node): Loc = Loc(file: c.file, line: lineAt(c, n.lo))

template capture(c: Ctx, body: untyped): seq[IStmt] =
  block:
    let saved = c.outp
    c.outp = @[]
    body
    let captured = c.outp
    c.outp = saved
    captured

proc emit(c: Ctx, s: IStmt) = c.outp.add s

proc pushScope(c: Ctx) = c.scopes.add initTable[string, VarInfo]()
proc popScope(c: Ctx) = discard c.scopes.pop()

proc lookup(c: Ctx, name: string, info: var VarInfo): bool =
  for i in countdown(c.scopes.high, 0):
    if name in c.scopes[i]:
      info = c.scopes[i][name]
      return true
  false

proc reserved(n: Node, name: string) =
  if name.startsWith("tx_") or name.startsWith("__"):
    bad(n, "names starting with `tx_` or `__` are reserved for the compiler")

proc declare(c: Ctx, n: Node, name: string, ty: Ty, mut: bool) =
  reserved(n, name)
  if name in c.scopes[^1]:
    bad(n, "`" & name & "` is already declared in this scope")
  c.scopes[^1][name] = VarInfo(ty: ty, mut: mut)

proc newTmp(c: Ctx): string =
  inc c.tmpN
  "tx_t" & $c.tmpN

proc typeOf(c: Ctx, n: Node): Ty =
  if n.kind != nkName: unsupported(n, "this kind of type")
  case n.text
  of "int", "int32_t": intTy(32, true)
  of "int8_t": intTy(8, true)
  of "int16_t": intTy(16, true)
  of "int64_t": intTy(64, true)
  of "uint8_t": intTy(8, false)
  of "uint16_t": intTy(16, false)
  of "uint32_t": intTy(32, false)
  of "uint64_t": intTy(64, false)
  of "size_t": sizeTy(c.target)
  of "bool": tBool
  of "double": tF64
  of "float": tF32
  of "void": tVoid
  of "str": tStr
  else: bad(n, "unknown type `" & n.text & "`")

# ------------------------------------------------------------------ literals

type LitKind = enum lkNone, lkInt, lkFloat

proc litKind(n: Node): LitKind =
  ## Is `n` an unsuffixed number literal, which takes its type from context?
  var m = n
  if m.kind == nkUnary and m.text == "-": m = m.kids[0]
  case m.kind
  of nkInt:
    if m.text.endsWith("u") or m.text.endsWith("ll") or m.text.endsWith("ull"): lkNone else: lkInt
  of nkFloat: (if m.text.endsWith("f"): lkNone else: lkFloat)
  else: lkNone

proc parseIntText(text: string): tuple[val: uint64, suffix: string, ok: bool] =
  var i = 0
  var base = 10'u64
  if text.len > 2 and text[0] == '0' and text[1] in {'x', 'X'}:
    base = 16
    i = 2
  elif text.len > 2 and text[0] == '0' and text[1] in {'b', 'B'}:
    base = 2
    i = 2
  elif text.len > 1 and text[0] == '0' and text[1] in Digits:
    base = 8
    i = 1
  var v = 0'u64
  var seen = false
  while i < text.len:
    let ch = text[i]
    var d = 99'u64
    if ch in Digits: d = uint64(ord(ch) - ord('0'))
    elif base == 16 and ch in {'a'..'f'}: d = uint64(ord(ch) - ord('a') + 10)
    elif base == 16 and ch in {'A'..'F'}: d = uint64(ord(ch) - ord('A') + 10)
    if d >= base: break
    if v > (high(uint64) - d) div base: return (0'u64, "", false)
    v = v * base + d
    seen = true
    inc i
  (v, text[i .. ^1], seen)

proc fits(val: uint64, neg: bool, t: Ty): bool =
  if t.signed:
    let maxPos = (1'u64 shl (t.bits - 1)) - 1
    if neg: val <= maxPos + 1 else: val <= maxPos
  else:
    (not neg or val == 0) and (t.bits == 64 or val < (1'u64 shl t.bits))

proc intLiteral(c: Ctx, n: Node, hint: Ty, neg: bool, whole: Node): IExpr =
  let (val, suffix, ok) = parseIntText(n.text)
  if not ok: bad(n, "this number is too large or malformed")
  var ty: Ty
  case suffix
  of "":
    if hint != nil and hint.isInt: ty = hint
    elif hint != nil and hint.isFloat:
      bad(n, "expected " & hint.name & ", found an integer literal", "write " & n.text & ".0")
    else: ty = intTy(32, true)
  of "u": ty = intTy(32, false)
  of "ll": ty = intTy(64, true)
  of "ull", "llu": ty = intTy(64, false)
  else: bad(n, "unknown number suffix `" & suffix & "`", "texel uses C's: u, ll, ull, f")
  if not fits(val, neg, ty):
    bad(whole, "the literal " & (if neg: "-" else: "") & n.text & " does not fit in " & ty.name,
        (if suffix == "" and ty.bits == 32: "add `ll` for a 64-bit literal" else: ""))
  intLit(ty, (if neg: cast[int64](0'u64 - val) else: cast[int64](val)), locOf(c, whole))

proc floatLiteral(c: Ctx, n: Node, hint: Ty, neg: bool, whole: Node): IExpr =
  var text = n.text
  var ty = tF64
  if text.endsWith("f") or text.endsWith("F"):
    text = text[0 .. ^2]
    ty = tF32
  elif hint != nil and hint.isFloat: ty = hint
  var v = 0.0
  try: v = parseFloat(text)
  except ValueError: bad(n, "malformed number")
  floatLit(ty, (if neg: -v else: v), locOf(c, whole))

# -------------------------------------------------------------- expressions

proc expr(c: Ctx, n: Node, hint: Ty = nil): IExpr
proc stmt(c: Ctx, n: Node)

proc cond(c: Ctx, n: Node): IExpr =
  let e = expr(c, n)
  let l = e.loc
  case e.ty.kind
  of tyBool: e
  of tyInt: binary(opNe, tBool, e, intLit(e.ty, 0, l), l)
  of tyFloat: binary(opNe, tBool, e, floatLit(e.ty, 0.0, l), l)
  else:
    bad(n, "a " & e.ty.name & " cannot be used as a condition",
        "conditions are bool, numbers (0 is false) or pointers, as in C")

proc assignTo(name: string, ty: Ty, v: IExpr, loc: Loc): IStmt =
  stmt(isAssign, loc, a = varRef(name, ty, loc), b = v)

proc mismatch(n: Node, what: string, want, got: Ty) {.noreturn.} =
  bad(n, what & ": expected " & want.name & ", found " & got.name,
      (if want.isNumeric and got.isNumeric: "convert explicitly with `as " & want.name & "`" else: ""))

proc keepEffect(c: Ctx, e: IExpr) =
  ## Evaluate an expression statement. Pure leaves vanish; anything else is kept
  ## because a checked operation can abort.
  if e.kind in {ieNone, ieVar, ieInt, ieFloat, ieBool, ieStr}: return
  emit(c, stmt(isExpr, e.loc, a = e))

proc finishSelect(c: Ctx, n: Node, cnd: IExpr, tS: seq[IStmt], tV: IExpr, eS: seq[IStmt],
                  eV: IExpr): IExpr =
  let l = cnd.loc
  if tV.ty.kind == tyVoid or eV.ty.kind == tyVoid:
    if tV.ty.kind != eV.ty.kind:
      bad(n, "one branch has a value and the other does not")
    emit(c, stmt(isIf, l, a = cnd, body = tS, els = eS))
    return voidExpr()
  if not (tV.ty == eV.ty):
    bad(n, "the branches have different types: " & tV.ty.name & " and " & eV.ty.name,
        (if tV.ty.isNumeric and eV.ty.isNumeric: "convert one with `as`" else: ""))
  if tS.len == 0 and eS.len == 0: return select(tV.ty, cnd, tV, eV, l)
  let tmp = newTmp(c)
  emit(c, stmt(isVar, l, name = tmp, ty = tV.ty))
  emit(c, stmt(isIf, l, a = cnd,
               body = tS & assignTo(tmp, tV.ty, tV, l),
               els = eS & assignTo(tmp, tV.ty, eV, l)))
  varRef(tmp, tV.ty, l)

proc blockValue(c: Ctx, n: Node, hint: Ty): IExpr

proc valueOf(c: Ctx, n: Node, hint: Ty): tuple[stmts: seq[IStmt], val: IExpr] =
  var v: IExpr
  let s = capture(c):
    v = (if n.kind == nkBlock: blockValue(c, n, hint) else: expr(c, n, hint))
  (s, v)

proc ifExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let cnd = cond(c, n.kids[0])
  let (tS, tV) = valueOf(c, n.kids[1], hint)
  if n.kids[2].kind == nkEmpty:
    let extra = capture(c):
      keepEffect(c, tV)
    emit(c, stmt(isIf, cnd.loc, a = cnd, body = tS & extra))
    return voidExpr()
  let (eS, eV) = valueOf(c, n.kids[2], hint)
  finishSelect(c, n, cnd, tS, tV, eS, eV)

proc binPair(c: Ctx, n: Node, op: string, a, b: IExpr): IExpr =
  ## Type-check `a <op> b` for already lowered operands and build the IR node.
  let l = locOf(c, n)
  const table = {"+": opAdd, "-": opSub, "*": opMul, "/": opDiv, "%": opMod, "+%": opWAdd,
                 "-%": opWSub, "*%": opWMul, "<<": opShl, ">>": opShr, "&": opAnd, "|": opOr,
                 "^": opXor, "==": opEq, "!=": opNe, "<": opLt, "<=": opLe, ">": opGt,
                 ">=": opGe}.toTable
  if op notin table: unsupported(n, "the operator `" & op & "`")
  let o = table[op]
  let isShift = o in {opShl, opShr}
  if not isShift and not (a.ty == b.ty):
    bad(n, "mismatched types for `" & op & "`: " & a.ty.name & " and " & b.ty.name,
        (if a.ty.isNumeric and b.ty.isNumeric: "texel does no implicit conversions; use `as`" else: ""))
  let t = a.ty
  var okTypes = false
  case o
  of opAdd, opSub, opMul, opDiv: okTypes = t.isNumeric
  of opMod, opWAdd, opWSub, opWMul, opAnd, opOr, opXor: okTypes = t.isInt
  of opShl, opShr: okTypes = t.isInt and b.ty.isInt
  of opEq, opNe: okTypes = t.isNumeric or t.kind == tyBool
  of opLt, opLe, opGt, opGe: okTypes = t.isNumeric
  else: discard
  if not okTypes:
    bad(n, "the operator `" & op & "` cannot be applied to " & t.name &
           (if isShift: " and " & b.ty.name else: ""))
  binary(o, (if o in {opEq, opNe, opLt, opLe, opGt, opGe}: tBool else: t), a, b, l)

proc logical(c: Ctx, n: Node): IExpr =
  let isAnd = n.text == "&&"
  let l = locOf(c, n)
  let a = cond(c, n.kids[0])
  var rv: IExpr
  let rs = capture(c):
    rv = cond(c, n.kids[1])
  if rs.len == 0: return binary((if isAnd: opLAnd else: opLOr), tBool, a, rv, l)
  let tmp = newTmp(c)
  emit(c, stmt(isVar, l, name = tmp, ty = tBool, a = a))
  let tv = varRef(tmp, tBool, l)
  emit(c, stmt(isIf, l, a = (if isAnd: tv else: unary(uoNot, tBool, tv, l)),
               body = rs & assignTo(tmp, tBool, rv, l)))
  tv

proc binaryExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let op = n.text
  if op in ["&&", "||"]: return logical(c, n)
  if op in ["|>", "??", "?:"]: unsupported(n, "the operator `" & op & "`")
  let isCmp = op in ["==", "!=", "<", "<=", ">", ">="]
  let h = if isCmp: nil else: hint
  var a, b: IExpr
  if litKind(n.kids[0]) != lkNone and litKind(n.kids[1]) == lkNone:
    b = expr(c, n.kids[1], h)
    a = expr(c, n.kids[0], b.ty)
  else:
    a = expr(c, n.kids[0], h)
    b = expr(c, n.kids[1], a.ty)
  binPair(c, n, op, a, b)

proc unaryExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let l = locOf(c, n)
  let k = n.kids[0]
  case n.text
  of "-":
    if k.kind == nkInt: return intLiteral(c, k, hint, true, n)
    if k.kind == nkFloat: return floatLiteral(c, k, hint, true, n)
    let e = expr(c, k, hint)
    if not e.ty.isNumeric: bad(n, "cannot negate a " & e.ty.name)
    unary(uoNeg, e.ty, e, l)
  of "+":
    let e = expr(c, k, hint)
    if not e.ty.isNumeric: bad(n, "unary `+` needs a number")
    e
  of "!": unary(uoNot, tBool, cond(c, k), l)
  of "~":
    let e = expr(c, k, hint)
    if not e.ty.isInt: bad(n, "`~` needs an integer, found " & e.ty.name)
    unary(uoBitNot, e.ty, e, l)
  else: unsupported(n, "the prefix operator `" & n.text & "`")

proc castExpr(c: Ctx, n: Node): IExpr =
  let target = typeOf(c, n.kids[1])
  let e = expr(c, n.kids[0])
  let ok = (e.ty.isNumeric and target.isNumeric) or (e.ty.kind == tyBool and target.isInt) or
           (e.ty == target)
  if not ok: bad(n, "cannot convert " & e.ty.name & " to " & target.name)
  if e.ty == target: e else: castTo(target, e, locOf(c, n))

proc writeValue(c: Ctx, e: IExpr, spec: string, n: Node) =
  let l = e.loc
  var digits = -1
  if spec.len > 0:
    if spec[0] == '.' and spec.len > 1 and spec[1 .. ^1].allCharsInSet(Digits) and e.ty.isFloat:
      digits = parseInt(spec[1 .. ^1])
    else: unsupported(n, "the format spec `" & spec & "` for " & e.ty.name)
  var call: IExpr
  case e.ty.kind
  of tyStr: call = builtinCall(bWriteStr, @[e], l)
  of tyBool: call = builtinCall(bWriteBool, @[e], l)
  of tyInt:
    call =
      if e.ty.signed: builtinCall(bWriteInt, @[(if e.ty.bits == 64: e else: castTo(intTy(64, true), e, l))], l)
      else: builtinCall(bWriteUint, @[(if e.ty.bits == 64: e else: castTo(intTy(64, false), e, l))], l)
  of tyFloat:
    call = builtinCall(bWriteFloat, @[(if e.ty.bits == 64: e else: castTo(tF64, e, l))], l, digits)
  of tyVoid: bad(n, "this has no value to print")
  emit(c, stmt(isExpr, l, a = call))

proc printCall(c: Ctx, n: Node): IExpr =
  if n.kids.len != 2: bad(n, "`print` takes exactly one argument")
  let a = n.kids[1]
  let l = locOf(c, n)
  if a.kind == nkInterp:
    for part in a.kids:
      if part.kind == nkStr:
        if part.text.len > 0: writeValue(c, strLit(part.text, l), "", part)
      else:
        writeValue(c, expr(c, part.kids[0]), part.text, part)
  else:
    writeValue(c, expr(c, a), "", a)
  emit(c, stmt(isExpr, l, a = builtinCall(bNewline, @[], l)))
  voidExpr()

proc callExpr(c: Ctx, n: Node): IExpr =
  let callee = n.kids[0]
  if callee.kind != nkName: unsupported(callee, "calling this kind of expression")
  if callee.text == "print": return printCall(c, n)
  if callee.text notin c.funcs:
    bad(callee, "unknown function `" & callee.text & "`")
  let sig = c.funcs[callee.text]
  if n.kids.len - 1 != sig.params.len:
    bad(n, "`" & callee.text & "` takes " & $sig.params.len & " argument(s), found " & $(n.kids.len - 1))
  var args: seq[IExpr]
  for i in 1 ..< n.kids.len:
    let an = n.kids[i]
    if an.kind in {nkNamedArg, nkBlock}: unsupported(an, "named and block arguments")
    let e = expr(c, an, sig.params[i - 1].ty)
    if not (e.ty == sig.params[i - 1].ty):
      mismatch(an, "argument " & $i & " of `" & callee.text & "`", sig.params[i - 1].ty, e.ty)
    args.add e
  call(callee.text, sig.ret, args, locOf(c, n))

proc expr(c: Ctx, n: Node, hint: Ty = nil): IExpr =
  let l = locOf(c, n)
  case n.kind
  of nkInt: intLiteral(c, n, hint, false, n)
  of nkFloat: floatLiteral(c, n, hint, false, n)
  of nkBool: boolLit(n.text == "true", l)
  of nkChar:
    if nfWide in n.flags:
      if n.text.runeLen != 1: bad(n, "a character literal holds exactly one character")
      intLit(intTy(32, false), int64(int(n.text.runeAt(0))), l)
    else:
      if n.text.len != 1 or ord(n.text[0]) > 127:
        bad(n, "this character does not fit in one byte", "use U'...' for a 32-bit character")
      intLit(intTy(8, false), int64(ord(n.text[0])), l)
  of nkStr: strLit(n.text, l)
  of nkInterp: bad(n, "a string with #{...} can only be passed to `print` for now",
                   "building strings is not implemented yet")
  of nkName:
    var info: VarInfo
    if lookup(c, n.text, info): varRef(n.text, info.ty, l)
    elif n.text in c.funcs: bad(n, "`" & n.text & "` is a function; call it with (...)")
    else: bad(n, "unknown name `" & n.text & "`")
  of nkTuple:
    if n.kids.len == 0: voidExpr() else: unsupported(n, "tuples")
  of nkUnary: unaryExpr(c, n, hint)
  of nkBinary: binaryExpr(c, n, hint)
  of nkCast: castExpr(c, n)
  of nkTernary, nkIf:
    if n.kind == nkIf: ifExpr(c, n, hint)
    else:
      let cnd = cond(c, n.kids[0])
      let (tS, tV) = valueOf(c, n.kids[1], hint)
      let (eS, eV) = valueOf(c, n.kids[2], hint)
      finishSelect(c, n, cnd, tS, tV, eS, eV)
  of nkCall: callExpr(c, n)
  of nkBlock: blockValue(c, n, hint)
  else: unsupported(n, "`" & kindName(n.kind) & "`")

# --------------------------------------------------------------- statements

proc blockStmts(c: Ctx, n: Node): seq[IStmt] =
  ## Lower a block whose value is discarded.
  capture(c):
    pushScope(c)
    if n.kind == nkBlock:
      for s in n.kids: stmt(c, s)
    else: stmt(c, n)
    popScope(c)

proc blockValue(c: Ctx, n: Node, hint: Ty): IExpr =
  ## Lower a block into the current statement list; returns its value (the last
  ## expression), or the void value.
  result = voidExpr()
  pushScope(c)
  for i, s in n.kids:
    if i < n.kids.high: stmt(c, s)
    elif s.kind in {nkLet, nkVar, nkConst, nkWhile, nkFor, nkAssign, nkReturn, nkBreak,
                    nkContinue, nkDefer}: stmt(c, s)
    else: result = expr(c, s, hint)
  popScope(c)

proc ifStmt(c: Ctx, n: Node) =
  let cnd = cond(c, n.kids[0])
  let body = blockStmts(c, n.kids[1])
  var els: seq[IStmt]
  let e = n.kids[2]
  if e.kind == nkIf:
    els = capture(c):
      ifStmt(c, e)
  elif e.kind != nkEmpty: els = blockStmts(c, e)
  emit(c, stmt(isIf, cnd.loc, a = cnd, body = body, els = els))

proc loopBody(c: Ctx, n: Node, loopVar = "", ty: Ty = nil): seq[IStmt] =
  inc c.loops
  result = capture(c):
    pushScope(c)
    if loopVar.len > 0: c.scopes[^1][loopVar] = VarInfo(ty: ty, mut: false)
    for s in n.kids: stmt(c, s)
    popScope(c)
  dec c.loops

proc stmt(c: Ctx, n: Node) =
  let l = locOf(c, n)
  case n.kind
  of nkLet, nkVar, nkConst:
    let nameNode = n.kids[0]
    var ann: Ty = nil
    if n.kids[1].kind != nkEmpty: ann = typeOf(c, n.kids[1])
    if n.kids[2].kind == nkEmpty:
      bad(n, "`" & nameNode.text & "` needs an initial value for now")
    let v = expr(c, n.kids[2], ann)
    if v.ty.kind == tyVoid: bad(n.kids[2], "this expression has no value")
    if ann != nil and not (v.ty == ann): mismatch(n.kids[2], "initializer of `" & nameNode.text & "`", ann, v.ty)
    declare(c, nameNode, nameNode.text, v.ty, n.kind == nkVar)
    emit(c, stmt(isVar, l, name = nameNode.text, ty = v.ty, a = v))
  of nkAssign:
    let t = n.kids[0]
    if t.kind != nkName: unsupported(t, "assigning to this kind of target")
    var info: VarInfo
    if not lookup(c, t.text, info): bad(t, "unknown name `" & t.text & "`")
    if not info.mut:
      bad(t, "cannot assign to `" & t.text & "`, which is not mutable", "declare it with `var`")
    var v: IExpr
    if n.text == "=":
      v = expr(c, n.kids[1], info.ty)
    else:
      let rhs = expr(c, n.kids[1], info.ty)
      v = binPair(c, n, n.text[0 .. ^2], varRef(t.text, info.ty, l), rhs)
    if not (v.ty == info.ty): mismatch(n.kids[1], "assignment to `" & t.text & "`", info.ty, v.ty)
    emit(c, assignTo(t.text, info.ty, v, l))
  of nkIf: ifStmt(c, n)
  of nkWhile:
    var cnd: IExpr
    let pre = capture(c):
      cnd = cond(c, n.kids[0])
    let body = loopBody(c, n.kids[1])
    if pre.len == 0: emit(c, stmt(isWhile, l, a = cnd, body = body))
    else:
      let guard = stmt(isIf, l, a = unary(uoNot, tBool, cnd, l), body = @[stmt(isBreak, l)])
      emit(c, stmt(isWhile, l, a = boolLit(true, l), body = pre & guard & body))
  of nkFor:
    let it = n.kids[1]
    if it.kind != nkRange: unsupported(it, "looping over this (only ranges `a..b` for now)")
    if n.kids[0].kind != nkName: unsupported(n.kids[0], "a loop pattern with several names")
    var lo, hi: IExpr
    if litKind(it.kids[0]) != lkNone and litKind(it.kids[1]) == lkNone:
      hi = expr(c, it.kids[1])
      lo = expr(c, it.kids[0], hi.ty)
    else:
      lo = expr(c, it.kids[0])
      hi = expr(c, it.kids[1], lo.ty)
    if not lo.ty.isInt or not (lo.ty == hi.ty):
      bad(it, "range bounds must be integers of the same type, found " & lo.ty.name & " and " & hi.ty.name)
    let name = n.kids[0].text
    reserved(n.kids[0], name)
    let body = loopBody(c, n.kids[2], name, lo.ty)
    emit(c, stmt(isForRange, l, name = name, ty = lo.ty, a = lo, b = hi, body = body,
                 inclusive = it.text == "..="))
  of nkReturn:
    let v = n.kids[0]
    if c.retTy.kind == tyVoid:
      if v.kind != nkEmpty: bad(v, "this function returns nothing")
      emit(c, stmt(isReturn, l))
    else:
      if v.kind == nkEmpty: bad(n, "this function must return a " & c.retTy.name)
      let e = expr(c, v, c.retTy)
      if not (e.ty == c.retTy): mismatch(v, "returned value", c.retTy, e.ty)
      emit(c, stmt(isReturn, l, a = e))
  of nkBreak:
    if c.loops == 0: bad(n, "`break` outside of a loop")
    emit(c, stmt(isBreak, l))
  of nkContinue:
    if c.loops == 0: bad(n, "`continue` outside of a loop")
    emit(c, stmt(isContinue, l))
  of nkBlock: emit(c, stmt(isBlock, l, body = blockStmts(c, n)))
  of nkFn, nkStruct, nkClass, nkMacro, nkImport, nkImportC, nkAnnotated:
    bad(n, "declarations of this kind are only allowed at the top level")
  else: keepEffect(c, expr(c, n))

# ---------------------------------------------------------------- functions

proc divergent(n: Node): bool =
  ## Does this node always `return` (so no value is needed at the end)?
  case n.kind
  of nkReturn: true
  of nkBlock: n.kids.len > 0 and divergent(n.kids[^1])
  of nkIf: n.kids[2].kind != nkEmpty and divergent(n.kids[1]) and divergent(n.kids[2])
  else: false

proc lowerFn(c: Ctx, n: Node): IFunc =
  let sig = c.funcs[n.text]
  c.scopes = @[]
  pushScope(c)
  for (pn, pt) in sig.params: c.scopes[^1][pn] = VarInfo(ty: pt, mut: false)
  c.retTy = sig.ret
  c.tmpN = 0
  c.loops = 0
  let body = n.kids[2]
  let stmts = capture(c):
    if sig.ret.kind == tyVoid:
      if body.kind == nkBlock:
        pushScope(c)
        for s in body.kids: stmt(c, s)
        popScope(c)
      else: keepEffect(c, expr(c, body))
    else:
      let v = (if body.kind == nkBlock: blockValue(c, body, sig.ret) else: expr(c, body, sig.ret))
      if v.ty.kind == tyVoid:
        if not divergent(body):
          bad(n, "function `" & n.text & "` must end with a value of type " & sig.ret.name,
              "make its last line an expression, or `return` a value")
      else:
        if not (v.ty == sig.ret): mismatch(body, "the value of `" & n.text & "`", sig.ret, v.ty)
        emit(c, stmt(isReturn, v.loc, a = v))
  IFunc(name: n.text, params: sig.params, ret: sig.ret, body: stmts, loc: locOf(c, n))

proc lowerModule*(file, src: string, tree: Node, target = Target(ptrBits: 64)): IProgram =
  ## Check a parsed file and lower it. Raises TexelError on the first problem.
  var c = Ctx(file: file, target: target)
  c.lineStarts = @[0]
  for i, ch in src:
    if ch == '\n': c.lineStarts.add i + 1
  var fns: seq[Node]
  for n in tree.kids:
    if n.kind != nkFn:
      bad(n, "only functions are supported at the top level for now")
    reserved(n, n.text)
    if n.text in c.funcs: bad(n, "function `" & n.text & "` is declared twice")
    var sig = Sig(ret: tVoid)
    for p in n.kids[0].kids:
      if p.kids[0].kind == nkEmpty: bad(p, "parameter `" & p.text & "` needs a type")
      if p.kids[1].kind != nkEmpty: unsupported(p, "default parameter values")
      sig.params.add (p.text, typeOf(c, p.kids[0]))
    if n.kids[1].kind != nkEmpty: sig.ret = typeOf(c, n.kids[1])
    if n.text == "main":
      if sig.params.len > 0: unsupported(n, "`main` with parameters")
      if sig.ret.kind != tyVoid and not (sig.ret == intTy(32, true)):
        bad(n, "`main` must return nothing or int")
    c.funcs[n.text] = sig
    fns.add n
  result = IProgram(file: file, target: target)
  for n in fns: result.funcs.add lowerFn(c, n)
