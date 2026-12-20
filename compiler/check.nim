## Front end, second half: type checking and lowering from the AST to the core IR.
## One pass. Everything that is an expression in the language (`if`, ternary,
## blocks, `&&` with side effects) is lowered here into statements plus pure
## expressions, so that no backend has to know about it.
import std/[tables, strutils, unicode, sets, os]
import ast, diag, ir, cimport

type
  VarInfo = object
    ty: Ty
    mut: bool
    byRef: bool               ## `var self`: stored as a pointer, used as the value
  Sig = object
    params: seq[Param]
    ret: Ty
    isMethod: bool
    mutSelf: bool
  Ctx = ref object
    file: string
    lineStarts: seq[int]
    target: Target
    funcs: Table[string, Sig]     ## free functions by name, methods as "Type.name"
    structs: Table[string, Ty]
    imports: Table[string, Header]   ## C headers by alias
    includeDirs: seq[string]
    cflags: seq[string]
    defaults: Table[string, seq[Node]]  ## struct field default expressions (nil = none)
    unsafeDepth: int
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
  if n.kind == nkTyPtr: return ptrTo(typeOf(c, n.kids[0]))
  if n.kind == nkTyFn:
    result = Ty(kind: tyFn, ret: tVoid)
    for i in 0 ..< n.kids.high: result.params.add typeOf(c, n.kids[i])
    if n.kids[^1].kind != nkEmpty: result.ret = typeOf(c, n.kids[^1])
    return
  if n.kind == nkField and n.kids[0].kind == nkName:
    let ns = n.kids[0].text
    if ns == "c":
      let t = cTypeNamed(c.target, n.text)
      if t.isNil: bad(n, "`c." & n.text & "` is not a C type", "c.int, c.uint, c.long, c.char, c.void, ...")
      return t
    if ns in c.imports:
      var t: Ty = nil
      try: t = c.imports[ns].typeNamed(n.text)
      except CImportError as e: bad(n, e.msg)
      if t.isNil: bad(n, "`" & n.text & "` is not a type declared by " & c.imports[ns].name)
      return t
    bad(n, "unknown namespace `" & ns & "`")
  if n.kind != nkName: unsupported(n, "this kind of type")
  if n.text in c.structs: return c.structs[n.text]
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

type LitKind = enum lkNone, lkInt, lkFloat, lkNull

proc litKind(n: Node): LitKind =
  ## Is `n` an unsuffixed number literal, which takes its type from context?
  var m = n
  if m.kind == nkUnary and m.text == "-": m = m.kids[0]
  case m.kind
  of nkInt:
    if m.text.endsWith("u") or m.text.endsWith("ll") or m.text.endsWith("ull"): lkNone else: lkInt
  of nkFloat: (if m.text.endsWith("f"): lkNone else: lkFloat)
  of nkNull: lkNull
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

proc isNs(c: Ctx, n: Node): bool =
  ## Is `n` the name of an imported header (and not shadowed by a variable)?
  if n.kind != nkName or n.text notin c.imports: return false
  for sc in c.scopes:
    if n.text in sc: return false
  true

proc litLike(c: Ctx, n: Node): bool =
  ## A number literal, or an imported constant: both take their type from context.
  if litKind(n) in {lkInt, lkFloat}: return true
  if n.kind == nkField and isNs(c, n.kids[0]):
    try: return c.imports[n.kids[0].text].member(n.text).kind in {cmInt, cmFloat}
    except CImportError: return false

proc cond(c: Ctx, n: Node): IExpr =
  let e = expr(c, n)
  let l = e.loc
  case e.ty.kind
  of tyBool: e
  of tyInt: binary(opNe, tBool, e, intLit(e.ty, 0, l), l)
  of tyFloat: binary(opNe, tBool, e, floatLit(e.ty, 0.0, l), l)
  of tyPtr, tyFn: binary(opNe, tBool, e, nullLit(e.ty, l), l)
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

proc hasCall(e: IExpr): bool =
  if e.kind in {ieCall, ieBuiltin}: return true
  for a in e.args:
    if hasCall(a): return true

proc sequenced(c: Ctx, es: var seq[IExpr]) =
  ## C leaves the order of evaluation of operands and arguments unspecified; texel
  ## defines it as left to right. When two or more operands contain a call, move
  ## every non-constant operand into a temporary, in order.
  var calls = 0
  for e in es:
    if hasCall(e): inc calls
  if calls < 2: return
  for e in es.mitems:
    if e.kind notin {ieInt, ieFloat, ieBool, ieStr, ieNull}:
      let t = newTmp(c)
      emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = e))
      e = varRef(t, e.ty, e.loc)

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
  of opEq, opNe: okTypes = t.isNumeric or t.kind == tyBool or t.isPtr or t.kind == tyFn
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
  if litLike(c, n.kids[0]) and not litLike(c, n.kids[1]):
    b = expr(c, n.kids[1], h)
    a = expr(c, n.kids[0], b.ty)
  else:
    a = expr(c, n.kids[0], h)
    b = expr(c, n.kids[1], a.ty)
  var ops = @[a, b]
  sequenced(c, ops)
  binPair(c, n, op, ops[0], ops[1])

proc varOf(name: string, info: VarInfo, l: Loc): IExpr =
  if info.byRef: deref(varRef(name, ptrTo(info.ty), l), l) else: varRef(name, info.ty, l)

proc needUnsafe(c: Ctx, n: Node, what: string) =
  if c.unsafeDepth == 0:
    bad(n, what & " is only allowed inside `unsafe`", "wrap it in an `unsafe` block")

proc isLvalue(e: IExpr): bool =
  case e.kind
  of ieVar, ieDeref, ieIndex: true
  of ieField: isLvalue(e.args[0])
  else: false

proc isPure(e: IExpr): bool =
  ## No side effects and no checked operation: safe to evaluate twice.
  case e.kind
  of ieVar, ieInt: true
  of ieField, ieDeref: isPure(e.args[0])
  of ieIndex: isPure(e.args[0]) and isPure(e.args[1])
  else: false

proc checkMutable(c: Ctx, t: Node) =
  case t.kind
  of nkName:
    var info: VarInfo
    if lookup(c, t.text, info) and not info.mut:
      bad(t, "cannot assign to `" & t.text & "`, which is not mutable",
          (if t.text == "self": "write `var self` to let this method change the struct" else: "declare it with `var`"))
  of nkField: checkMutable(c, t.kids[0])
  else: discard    # through a pointer or an index: the pointee is the target

proc fieldExpr(c: Ctx, n: Node): IExpr =
  let l = locOf(c, n)
  var obj = expr(c, n.kids[0])
  if n.kind == nkArrow:
    if not (obj.ty.isPtr and obj.ty.elem.kind == tyStruct):
      bad(n, "`->` needs a pointer to a struct, found " & obj.ty.name, "use `.` on a struct value")
    needUnsafe(c, n, "following a pointer")
    obj = deref(obj, l)
  elif obj.ty.isPtr:
    bad(n, "this is a " & obj.ty.name & "; use `->` to reach its fields")
  if obj.ty.kind != tyStruct: bad(n, "a " & obj.ty.name & " has no fields")
  for (fname, fty) in obj.ty.fields:
    if fname == n.text: return field(obj, fname, fty, l)
  bad(n, obj.ty.name & " has no field `" & n.text & "`")

proc indexExpr(c: Ctx, n: Node): IExpr =
  let l = locOf(c, n)
  let base = expr(c, n.kids[0])
  if not base.ty.isPtr or base.ty.elem.kind == tyVoid:
    bad(n, "cannot index a " & base.ty.name)
  needUnsafe(c, n, "indexing a pointer")
  let idx = expr(c, n.kids[1])
  if not idx.ty.isInt: bad(n.kids[1], "an index must be an integer, found " & idx.ty.name)
  indexPtr(base, idx, l)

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
  of "&":
    needUnsafe(c, n, "taking an address")
    let e = expr(c, k)
    if not isLvalue(e): bad(n, "cannot take the address of this expression")
    addrOf(e, l)
  of "*":
    needUnsafe(c, n, "dereferencing a pointer")
    let e = expr(c, k)
    if not e.ty.isPtr or e.ty.elem.kind == tyVoid: bad(n, "cannot dereference a " & e.ty.name)
    deref(e, l)
  else: unsupported(n, "the prefix operator `" & n.text & "`")

proc castExpr(c: Ctx, n: Node): IExpr =
  let target = typeOf(c, n.kids[1])
  let e = expr(c, n.kids[0])
  let ok = (e.ty.isNumeric and target.isNumeric) or (e.ty.kind == tyBool and target.isInt) or
           (e.ty == target) or (e.ty.isPtr and target.isPtr)
  if e.ty.isPtr and target.isPtr: needUnsafe(c, n, "converting a pointer type")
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
  of tyStruct, tyPtr, tyFn: bad(n, "a " & e.ty.name & " cannot be printed yet")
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

proc checkArgs(c: Ctx, n: Node, what: string, params: seq[Param], first: int,
               fromArg: int): seq[IExpr] =
  ## Lower and type-check call arguments n.kids[fromArg..] against params[first..].
  let want = params.len - first
  let got = n.kids.len - fromArg
  if got != want:
    bad(n, "`" & what & "` takes " & $want & " argument(s), found " & $got)
  for i in 0 ..< got:
    let an = n.kids[fromArg + i]
    if an.kind in {nkNamedArg, nkBlock}: unsupported(an, "named and block arguments")
    let pt = params[first + i].ty
    let e = expr(c, an, pt)
    if not (e.ty == pt): mismatch(an, "argument " & $(i + 1) & " of `" & what & "`", pt, e.ty)
    result.add e

proc structLiteral(c: Ctx, n: Node, st: Ty): IExpr =
  let l = locOf(c, n)
  var vals: seq[IExpr]          # in source order, defaults last
  var idx: seq[int]             # field index of each entry of vals
  var seen = newSeq[bool](st.fields.len)
  for i in 1 ..< n.kids.len:
    let a = n.kids[i]
    if a.kind != nkNamedArg:
      bad(a, "struct fields are written `name: value`", "e.g. " & st.sname & "(" &
          (if st.fields.len > 0: st.fields[0].name else: "x") & ": ...)")
    var f = -1
    for k, fl in st.fields:
      if fl.name == a.text: f = k
    if f < 0: bad(a, st.sname & " has no field `" & a.text & "`")
    if seen[f]: bad(a, "field `" & a.text & "` is given twice")
    seen[f] = true
    let v = expr(c, a.kids[0], st.fields[f].ty)
    if not (v.ty == st.fields[f].ty): mismatch(a.kids[0], "field `" & a.text & "`", st.fields[f].ty, v.ty)
    vals.add v
    idx.add f
  for f, fl in st.fields:
    if seen[f]: continue
    if st.cname.len > 0: continue          # a C struct: fields left out are zero, as in C
    let d = c.defaults[st.sname][f]
    if d.isNil: bad(n, "missing field `" & fl.name & "` of " & st.sname)
    let v = expr(c, d, fl.ty)
    if not (v.ty == fl.ty): mismatch(d, "default of field `" & fl.name & "`", fl.ty, v.ty)
    vals.add v
    idx.add f
  sequenced(c, vals)
  var byField = newSeq[IExpr](st.fields.len)
  for k, f in idx: byField[f] = vals[k]
  structLit(st, byField, l)

proc methodCall(c: Ctx, n: Node): IExpr =
  let callee = n.kids[0]
  let l = locOf(c, n)
  let objNode = callee.kids[0]
  var info: VarInfo
  if objNode.kind == nkName and not lookup(c, objNode.text, info) and objNode.text in c.structs:
    unsupported(callee, "calling `" & objNode.text & "." & callee.text & "` (functions on a type)")
  let obj = expr(c, objNode)
  if obj.ty.isPtr and obj.ty.elem.kind == tyStruct:
    bad(callee, "this is a " & obj.ty.name & "; methods are called on struct values", "use `(*p)." & callee.text & "(...)`")
  if obj.ty.kind != tyStruct: bad(callee, "a " & obj.ty.name & " has no methods")
  let key = obj.ty.sname & "__" & callee.text
  if key notin c.funcs: bad(callee, obj.ty.sname & " has no method `" & callee.text & "`")
  let sig = c.funcs[key]
  var args: seq[IExpr]
  if sig.mutSelf:
    if not isLvalue(obj):
      bad(objNode, "`" & callee.text & "` changes its receiver, which must be a variable or a field")
    checkMutable(c, objNode)
    args.add addrOf(obj, l)
  else: args.add obj
  args.add checkArgs(c, n, callee.text, sig.params, 1, 1)
  sequenced(c, args)
  call(key, sig.ret, args, l)

proc nsMember(c: Ctx, n: Node, hint: Ty): IExpr =
  ## `ns.NAME` where ns is an imported header: a constant or a global variable.
  let l = locOf(c, n)
  var m: CMember
  try: m = c.imports[n.kids[0].text].member(n.text)
  except CImportError as e: bad(n, e.msg)
  case m.kind
  of cmInt:
    let fitsInt = m.ival >= -2147483648'i64 and m.ival <= 2147483647'i64
    var h = hint
    if h.isNil or not h.isNumeric: h = cTypeNamed(c.target, (if fitsInt: "int" else: "long"))
    if h.isFloat: bad(n, "`" & n.text & "` is an integer constant, expected " & h.name, "convert with `as`")
    let node = newNode(nkInt, n.lo, n.hi, $(if m.ival < 0: 0'u64 - cast[uint64](m.ival) else: uint64(m.ival)))
    intLiteral(c, node, h, m.ival < 0, n)
  of cmFloat:
    let node = newNode(nkFloat, n.lo, n.hi, $abs(m.fval))
    floatLiteral(c, node, hint, m.fval < 0, n)
  of cmVar: IExpr(kind: ieCVar, ty: m.ty, sval: n.text, loc: l)
  of cmFunc: bad(n, "`" & n.text & "` is a C function; call it with (...)")
  of cmType: bad(n, "`" & n.text & "` is a type, not a value")

proc cCall(c: Ctx, n: Node): IExpr =
  ## `ns.name(args)`: a C function, or construction of a C struct.
  let callee = n.kids[0]
  let l = locOf(c, n)
  let h = c.imports[callee.kids[0].text]
  var m: CMember
  var failure = ""
  try: m = h.member(callee.text)
  except CImportError as e: failure = e.msg
  if failure.len > 0 or m.kind != cmFunc:
    var t: Ty = nil
    try: t = h.typeNamed(callee.text)
    except CImportError as e: bad(callee, e.msg)
    if t != nil and t.kind == tyStruct:
      if t.opaque: bad(callee, t.name & " has fields texel cannot see, so it cannot be built here")
      return structLiteral(c, n, t)
    bad(callee, (if failure.len > 0: failure else: "`" & callee.text & "` is not a function"))
  needUnsafe(c, callee, "calling a C function")
  let ft = m.ty
  let given = n.kids.len - 1
  if given < ft.params.len or (given > ft.params.len and not ft.variadic):
    bad(n, "`" & callee.text & "` takes " & (if ft.variadic: "at least " else: "") & $ft.params.len &
           " argument(s), found " & $given)
  var args: seq[IExpr]
  for i in 0 ..< given:
    let an = n.kids[i + 1]
    if an.kind in {nkNamedArg, nkBlock}: unsupported(an, "named and block arguments")
    if i < ft.params.len:
      var e = expr(c, an, ft.params[i])
      if not (e.ty == ft.params[i]):
        mismatch(an, "argument " & $(i + 1) & " of `" & callee.text & "`", ft.params[i], e.ty)
      # C declares the callback with its own spelling (`const void *`); cast to exactly that
      if ft.params[i].kind == tyFn and ft.params[i].cname.len > 0 and e.kind == ieFnRef:
        e = castTo(ft.params[i], e, e.loc)
      if i < ft.pspell.len and ft.pspell[i].len > 0 and e.ty.kind == tyPtr:
        e = castTo(Ty(kind: tyPtr, elem: e.ty.elem, cname: ft.pspell[i]), e, e.loc)
      args.add e
    else:   # the `...` part: C passes these with its default promotions, so only allow what needs none
      let e = expr(c, an)
      let ok = (e.ty.isInt and e.ty.bits >= 32) or (e.ty.kind == tyFloat and e.ty.bits == 64) or
               e.ty.isPtr or e.ty.kind == tyBool
      if not ok:
        bad(an, "a " & e.ty.name & " cannot be passed as a variadic argument",
            (if e.ty.kind == tyFloat: "pass a `double`: `x as double`" else: "convert it to c.int or a 64-bit type with `as`"))
      args.add e
  sequenced(c, args)
  cCall(callee.text, ft.ret, args, l)

proc ptrCall(c: Ctx, n: Node, fnExpr: IExpr): IExpr =
  ## Call through a function-pointer value.
  let ft = fnExpr.ty
  let given = n.kids.len - 1
  if given != ft.params.len:
    bad(n, "this function pointer takes " & $ft.params.len & " argument(s), found " & $given)
  var args = @[fnExpr]
  for i in 0 ..< given:
    let an = n.kids[i + 1]
    let e = expr(c, an, ft.params[i])
    if not (e.ty == ft.params[i]): mismatch(an, "argument " & $(i + 1), ft.params[i], e.ty)
    args.add e
  sequenced(c, args)
  IExpr(kind: ieCallPtr, ty: ft.ret, args: args, loc: locOf(c, n))

proc callExpr(c: Ctx, n: Node): IExpr =
  let callee = n.kids[0]
  let l = locOf(c, n)
  if callee.kind == nkField:
    if isNs(c, callee.kids[0]): return cCall(c, n)
    return methodCall(c, n)
  if callee.kind != nkName: unsupported(callee, "calling this kind of expression")
  block localFnPointer:
    var info: VarInfo
    if lookup(c, callee.text, info) and info.ty.kind == tyFn:
      return ptrCall(c, n, varOf(callee.text, info, l))
  case callee.text
  of "print": return printCall(c, n)
  of "sizeof":
    if n.kids.len != 2: bad(n, "`sizeof` takes one type")
    let t = typeOf(c, n.kids[1])
    if t.kind == tyVoid: bad(n.kids[1], "void has no size")
    return sizeOfTy(t, sizeTy(c.target), l)
  of "alloc":
    needUnsafe(c, callee, "`alloc`")
    if n.kids.len != 3: bad(n, "`alloc` takes a type and a count", "alloc(int32_t, 100)")
    let t = typeOf(c, n.kids[1])
    if t.kind == tyVoid: bad(n.kids[1], "cannot allocate void")
    let cnt = expr(c, n.kids[2], sizeTy(c.target))
    if not (cnt.ty == sizeTy(c.target)):
      mismatch(n.kids[2], "the count of `alloc`", sizeTy(c.target), cnt.ty)
    return IExpr(kind: ieBuiltin, builtin: bAlloc, ty: ptrTo(t), tyArg: t, args: @[cnt], loc: l)
  of "free":
    needUnsafe(c, callee, "`free`")
    if n.kids.len != 2: bad(n, "`free` takes one pointer")
    let p = expr(c, n.kids[1])
    if not p.ty.isPtr: bad(n.kids[1], "`free` needs a pointer, found " & p.ty.name)
    return builtinCall(bFree, @[p], l)
  else: discard
  if callee.text in c.structs:
    return structLiteral(c, n, c.structs[callee.text])
  if callee.text notin c.funcs:
    bad(callee, "unknown function `" & callee.text & "`")
  let sig = c.funcs[callee.text]
  var args = checkArgs(c, n, callee.text, sig.params, 0, 1)
  sequenced(c, args)
  call(callee.text, sig.ret, args, l)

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
  of nkCStr: IExpr(kind: ieCStr, ty: ptrTo(cTypeNamed(c.target, "char")), sval: n.text, loc: l)
  of nkInterp: bad(n, "a string with #{...} can only be passed to `print` for now",
                   "building strings is not implemented yet")
  of nkName:
    var info: VarInfo
    if lookup(c, n.text, info): varOf(n.text, info, l)
    elif n.text in c.funcs:
      let sig = c.funcs[n.text]
      if sig.isMethod: bad(n, "`" & n.text & "` is a method; call it as `value." & n.text & "(...)`")
      var ft = Ty(kind: tyFn, ret: sig.ret)
      for p in sig.params: ft.params.add p.ty
      IExpr(kind: ieFnRef, ty: ft, sval: n.text, loc: l)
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
  of nkNull:
    if hint == nil or hint.kind notin {tyPtr, tyFn}:
      bad(n, "NULL needs a pointer type from its context", "write `let p: T* = NULL`")
    nullLit(hint, l)
  of nkField:
    if isNs(c, n.kids[0]): nsMember(c, n, hint) else: fieldExpr(c, n)
  of nkArrow: fieldExpr(c, n)
  of nkIndex: indexExpr(c, n)
  of nkUnsafe:
    inc c.unsafeDepth
    let v = (if n.kids[0].kind == nkBlock: blockValue(c, n.kids[0], hint) else: expr(c, n.kids[0], hint))
    dec c.unsafeDepth
    v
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
    var lhs: IExpr
    case t.kind
    of nkName:
      var info: VarInfo
      if not lookup(c, t.text, info): bad(t, "unknown name `" & t.text & "`")
      checkMutable(c, t)
      lhs = varOf(t.text, info, locOf(c, t))
    of nkField, nkArrow:
      checkMutable(c, t)
      lhs = fieldExpr(c, t)
    of nkIndex: lhs = indexExpr(c, t)
    of nkUnary:
      if t.text != "*": bad(t, "cannot assign to this expression")
      lhs = expr(c, t)
    else: bad(t, "cannot assign to this expression")
    if not isLvalue(lhs): bad(t, "cannot assign to this expression")
    let what = if t.kind == nkName: "assignment to `" & t.text & "`" else: "assignment"
    var v: IExpr
    if n.text == "=":
      v = expr(c, n.kids[1], lhs.ty)
    else:
      var target = lhs
      if not isPure(lhs):     # evaluate the target's address once
        let pt = newTmp(c)
        emit(c, stmt(isVar, l, name = pt, ty = ptrTo(lhs.ty), a = addrOf(lhs, l)))
        target = deref(varRef(pt, ptrTo(lhs.ty), l), l)
      let rhs = expr(c, n.kids[1], lhs.ty)
      v = binPair(c, n, n.text[0 .. ^2], target, rhs)
      lhs = target
    if not (v.ty == lhs.ty): mismatch(n.kids[1], what, lhs.ty, v.ty)
    emit(c, stmt(isAssign, l, a = lhs, b = v))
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
    if litLike(c, it.kids[0]) and not litLike(c, it.kids[1]):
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

proc lowerFn(c: Ctx, n: Node, key: string, selfTy: Ty): IFunc =
  let sig = c.funcs[key]
  c.scopes = @[]
  pushScope(c)
  c.unsafeDepth = 0
  for i, (pn, pt) in sig.params:
    if i == 0 and sig.isMethod:
      c.scopes[^1][pn] = VarInfo(ty: selfTy, mut: sig.mutSelf, byRef: sig.mutSelf)
    else: c.scopes[^1][pn] = VarInfo(ty: pt, mut: false)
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
  IFunc(name: key, params: sig.params, ret: sig.ret, body: stmts, loc: locOf(c, n))

proc lowerModule*(file, src: string, tree: Node, target = Target(ptrBits: 64),
                  includeDirs: seq[string] = @[], cflags: seq[string] = @[]): IProgram =
  ## Check a parsed file and lower it. Raises TexelError on the first problem.
  var c = Ctx(file: file, target: target, includeDirs: includeDirs, cflags: cflags)
  c.lineStarts = @[0]
  for i, ch in src:
    if ch == '\n': c.lineStarts.add i + 1
  var prog = IProgram(file: file, target: target)
  const builtinNames = ["print", "sizeof", "alloc", "free"]
  const typeNames = ["int", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t",
                     "uint32_t", "uint64_t", "size_t", "bool", "double", "float", "void", "str"]
  # 1. struct names, so fields and signatures can refer to any of them
  var structNodes: Table[string, Node]
  for n in tree.kids:
    case n.kind
    of nkStruct:
      reserved(n, n.text)
      if n.text in typeNames or n.text in structNodes:
        bad(n, "the type name `" & n.text & "` is already taken")
      if n.kids[0].kind != nkEmpty: unsupported(n.kids[0], "inheritance")
      structNodes[n.text] = n
      c.structs[n.text] = Ty(kind: tyStruct, sname: n.text)
    of nkClass: unsupported(n, "classes")
    of nkFn: discard
    of nkImportC:
      var alias = n.text.splitFile.name
      if n.kids[0].kind == nkName: alias = n.kids[0].text
      if alias in c.imports or alias == "c": bad(n, "the name `" & alias & "` is already used by another import")
      var quoted = false
      for d in c.includeDirs:
        if fileExists(d / n.text): quoted = true
      try: c.imports[alias] = openHeader(n.text, quoted, c.includeDirs, target, c.cflags)
      except CImportError as e: bad(n, e.msg)
      prog.includes.add (n.text, quoted)
    of nkAnnotated:
      if n.kids[^1].kind != nkFn: unsupported(n, "attributes on this declaration")
      for a in n.kids[0 ..< ^1]:
        if a.text != "cabi": unsupported(a, "the attribute @" & a.text)
    else: bad(n, "only functions, structs and C imports are supported at the top level for now")
  # 2. struct fields, in dependency order (a struct holds earlier structs by value)
  var visiting, done: HashSet[string]
  proc resolve(name: string) =
    if name in done: return
    let n = structNodes[name]
    if name in visiting: bad(n, "struct " & name & " contains itself", "hold a pointer instead: " & name & "*")
    visiting.incl name
    let st = c.structs[name]
    var defaults: seq[Node]
    for m in n.kids[1 .. ^1]:
      case m.kind
      of nkFieldDecl:
        if m.kids[0].kind == nkEmpty: bad(m, "field `" & m.text & "` needs a type")
        for (fname, _) in st.fields:
          if fname == m.text: bad(m, "field `" & m.text & "` is declared twice")
        let ft = typeOf(c, m.kids[0])
        if ft.kind == tyStruct: resolve(ft.sname)
        if ft.kind == tyVoid: bad(m.kids[0], "a field cannot be void")
        st.fields.add (m.text, ft)
        defaults.add (if m.kids[1].kind == nkEmpty: nil else: m.kids[1])
      of nkFn: discard
      else: unsupported(m, "`" & kindName(m.kind) & "` inside a struct")
    if st.fields.len == 0: bad(n, "struct " & name & " needs at least one field")
    c.defaults[name] = defaults
    visiting.excl name
    done.incl name
    prog.structs.add st
  for n in tree.kids:
    if n.kind == nkStruct: resolve(n.text)
  # 3. function and method signatures
  type Item = tuple[node: Node, key: string, selfTy: Ty]
  var items: seq[Item]
  proc register(n: Node, key: string, selfTy: Ty) =
    reserved(n, n.text)
    if key in c.funcs: bad(n, "`" & n.text & "` is declared twice")
    var sig = Sig(ret: tVoid)
    for i, p in n.kids[0].kids:
      if i == 0 and selfTy != nil:
        if p.text != "self": bad(p, "the first parameter of a method must be `self`",
                                  "functions on a type itself are not supported yet")
        sig.isMethod = true
        sig.mutSelf = nfVar in p.flags
        if p.kids[0].kind != nkEmpty: bad(p, "`self` takes its type from the struct; remove the annotation")
        sig.params.add ("self", (if sig.mutSelf: ptrTo(selfTy) else: selfTy))
        continue
      if nfVar in p.flags: unsupported(p, "`var` on a parameter other than `self`")
      if p.text == "self": bad(p, "`self` can only be the first parameter of a method")
      if p.kids[0].kind == nkEmpty: bad(p, "parameter `" & p.text & "` needs a type")
      if p.kids[1].kind != nkEmpty: unsupported(p, "default parameter values")
      sig.params.add (p.text, typeOf(c, p.kids[0]))
    if n.kids[1].kind != nkEmpty: sig.ret = typeOf(c, n.kids[1])
    if n.kids[2].kind == nkEmpty: bad(n, "`" & n.text & "` has no body")
    if selfTy == nil and n.text == "main":
      if sig.params.len > 0: unsupported(n, "`main` with parameters")
      if sig.ret.kind != tyVoid and not (sig.ret == intTy(32, true)):
        bad(n, "`main` must return nothing or int")
    c.funcs[key] = sig
    items.add (n, key, selfTy)
  for n0 in tree.kids:
    let n = if n0.kind == nkAnnotated and n0.kids[^1].kind == nkFn: n0.kids[^1] else: n0
    case n.kind
    of nkFn:
      if n.text in builtinNames: bad(n, "`" & n.text & "` is a built-in function")
      if n.text in c.structs: bad(n, "`" & n.text & "` is already a struct")
      register(n, n.text, nil)
    of nkStruct:
      for m in n.kids[1 .. ^1]:
        if m.kind == nkFn: register(m, n.text & "__" & m.text, c.structs[n.text])
    else: discard
  for it in items: prog.funcs.add lowerFn(c, it.node, it.key, it.selfTy)
  prog
