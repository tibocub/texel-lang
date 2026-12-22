## Front end, second half: type checking and lowering from the AST to the core IR.
## One pass. Everything that is an expression in the language (`if`, ternary,
## blocks, `&&` with side effects) is lowered here into statements plus pure
## expressions, so that no backend has to know about it.
import std/[sequtils, tables, strutils, unicode, sets, os]
import ast, diag, ir, cimport, parser, nogc

type
  FrameItem = tuple[name: string, ty: Ty, code: seq[IStmt]]  ## code non-empty: a `defer`
  VarInfo = object
    ty: Ty
    mut: bool
    byRef: bool               ## `var self`: stored as a pointer, used as the value
    captured: bool            ## a copy a closure made of an outer variable
    moved: bool               ## an `own[T]` whose value has been handed on (reading it is an error until it is assigned again)
    loopDepth: int            ## c.loops where it was declared
    global: bool              ## a top-level `var`: static storage, never captured by a closure
  CaptureCtx = ref object      ## a lambda being lowered
    base: int                  ## scopes.len when it began: variables below that are outside it
    caps: seq[Field]           ## outer variables it uses, in order (copied into its environment)
    entry: seq[IStmt]          ## statements that load them at the top of its body
    frame: int                 ## index of its outermost ownership frame
    envRefs: seq[IExpr]        ## the `ieEnvField` nodes above, patched with the closure id once known
  Sig = object
    params: seq[Param]
    ret: Ty
    isMethod: bool
    mutSelf: bool
    refs: seq[bool]               ## per parameter: `var p: T` or `ref p: T`, passed as a pointer to the caller's value
    ro: seq[bool]                 ## per parameter: it is a `ref` (the callee may only read it)
    defaults: seq[Node]           ## per parameter: its default value (an expression, checked at each call that omits it) or nil
  Item = tuple[node: Node, key: string, selfTy: Ty, tp: Table[string, Ty]]
  ReplInfo* = ref object
    ## The REPL runs each input as the body of `repl_input`, in a frame that outlives it: the variables
    ## earlier inputs left (`vars`, in) are visible, the ones this input leaves are reported (`vars`, out)
    ## and its own top-level variables are not released at its end.
    vars*: seq[tuple[name: string, ty: Ty, mut: bool]]
    ## A closure made by one input can be called by a later one, so closure numbers and lambda names go on counting across inputs, and the
    ## lambdas of earlier inputs stay in every later program (`closures`, `lams`, `lamN`: the state after the last input that worked).
    closures*: seq[IClosure]
    lams*: seq[IFunc]
    lamN*: int
  OpFn = object                       ## a user-defined operator: `fn +(a: Vec2, b: Vec2): Vec2`
    key: string                       ## the function's name in the IR
    params: seq[Ty]
    ret: Ty
  Ctx = ref object
    ops: Table[string, seq[OpFn]]      ## operator symbol -> its definitions (overloaded by operand types)
    structNodes: Table[string, Node]   ## declarations of plain (non-generic) types
    flagSets: Table[string, seq[string]]  ## `flags` types and their names, in bit order
    captures: seq[CaptureCtx]      ## lambdas being lowered, outermost first
    closures: seq[IClosure]
    lambdas: seq[IFunc]
    lamN: int
    visiting, done: HashSet[string]
    outStructs: seq[Ty]            ## every struct/class/enum, dependencies first
    repl: ReplInfo
    replSeeded: HashSet[string]    ## variables of earlier inputs: a new `let` of the same name replaces them
    outIfaces: seq[Ty]             ## every interface
    ifaceFns: seq[IFunc]           ## their methods (signatures only)
    items: seq[Item]               ## functions and methods still to lower
    tp: Table[string, Ty]          ## type parameters in scope (while resolving an instance)
    generics: Table[string, Node]  ## generic type declarations
    genericFns: Table[string, Node]
    variantAlias: Table[string, tuple[g, v: string]]  ## `ok`, `err`, `some`, `none`
    sm: SourceMap
    file: string
    consts: Table[string, Node]    ## top-level constants, lowered afresh at each use
    globalDecls: seq[Node]         ## top-level `var` declarations, in order
    globalScope: Table[string, VarInfo]
    constDepth: int
    target: Target
    funcs: Table[string, Sig]     ## free functions by name, methods as "Type.name"
    structs: Table[string, Ty]
    imports: Table[string, Header]   ## C headers by alias
    includeDirs: seq[string]
    cflags: seq[string]
    defaults: Table[string, seq[Node]]  ## struct field default expressions (nil = none)
    unsafeDepth: int
    scopes: seq[Table[string, VarInfo]]
    frames: seq[seq[FrameItem]]    ## what runs when each scope ends: releases of counted values, and `defer`red code
    loopFrames: seq[int]      ## frames.len when each enclosing loop's body began
    outp: seq[IStmt]          ## statements being built
    retTy: Ty
    selfTy: Ty                     ## the struct or class whose method is being lowered (nil in a plain function)
    tmpN: int
    loops: int
    paramScope: int                ## index of the scope that holds the current function's parameters

proc bad(n: Node, msg: string, hint = "") {.noreturn.} =
  raise newErr(msg, n.lo, n.hi, hint)

proc unsupported(n: Node, what: string) {.noreturn.} =
  bad(n, what & " is not supported by the compiler yet")

proc locOf(c: Ctx, n: Node): Loc =
  let (file, line) = c.sm.lineAt(n.lo)
  Loc(file: file, line: line, lo: n.lo, hi: n.hi)

proc emit(c: Ctx, s: IStmt) = c.outp.add s

proc newTmpName(c: Ctx): string =
  inc c.tmpN
  "tx_t" & $c.tmpN

proc newTmp(c: Ctx): string = newTmpName(c)

# --- ownership ------------------------------------------------------------
# A value of a counted type (a class, or a struct holding one) is either BORROWED (a variable,
# a field: someone else holds the reference) or OWNED (`IExpr.owned`: a call result or a `new`,
# which carries one reference that whoever receives it must take or release). Locals and
# temporaries that own a reference are listed in `frames` and released when their scope ends,
# also on `return`, `break` and `continue`. Parameters are borrowed and never released by the callee.

proc releaseStmts(items: seq[FrameItem], loc: Loc, skip = ""): seq[IStmt] =
  for i in countdown(items.high, 0):
    if items[i].code.len > 0:
      result.add stmt(isBlock, loc, body = items[i].code)
      continue
    if items[i].name == skip: continue
    result.add stmt(isRelease, loc, a = varRef(items[i].name, items[i].ty, loc))

proc pushFrame(c: Ctx) = c.frames.add @[]

proc popFrameStmts(c: Ctx, loc: Loc): seq[IStmt] =
  result = releaseStmts(c.frames[^1], loc)
  discard c.frames.pop()

proc track(c: Ctx, name: string, ty: Ty) =
  if needsRc(ty): c.frames[^1].add (name, ty, newSeq[IStmt]())

template capture(c: Ctx, body: untyped): seq[IStmt] =
  ## Collect the statements `body` emits; temporaries it owns are released at the end of them.
  block:
    let saved = c.outp
    c.outp = @[]
    pushFrame(c)
    body
    let rel = popFrameStmts(c, Loc())
    c.outp.add rel
    let captured = c.outp
    c.outp = saved
    captured

template captureOpen(c: Ctx, frameItems: untyped, body: untyped): seq[IStmt] =
  ## Like `capture`, but the caller releases `frameItems` itself, after it has used the value
  ## `body` computed (the value may be read from those temporaries).
  block:
    let saved = c.outp
    c.outp = @[]
    pushFrame(c)
    body
    frameItems = c.frames.pop()
    let captured = c.outp
    c.outp = saved
    captured

proc pushScope(c: Ctx) =
  c.scopes.add initTable[string, VarInfo]()
  pushFrame(c)

proc popScope(c: Ctx, loc = Loc()) =
  discard c.scopes.pop()
  let cleanup = popFrameStmts(c, loc)
  # after a `return`, `break` or `continue` that ends the block nothing runs: the cleanup was already done at the jump
  if c.outp.len > 0 and c.outp[^1].kind in {isReturn, isBreak, isContinue}: return
  c.outp.add cleanup

proc badAt(loc: Loc, msg: string, hint = "") {.noreturn.} =
  raise newErr(msg, loc.lo, loc.hi, hint)

proc takeOwn(c: Ctx, e: IExpr): IExpr =
  ## An `own[T]` has one owner, so using one as a value moves it: only a variable can be moved from,
  ## and it is not readable again until it is assigned.
  # a variable, or the payload of a variable holding an enum (a `match` arm, `?`, `??` taking it out)
  var root = e
  if e.kind == ieVarField and e.args[0].kind == ieVar: root = e.args[0]
  if root.kind != ieVar:
    badAt(e.loc, "cannot move an `own` value out of this place",
          "it has exactly one owner; use it where it is (`p.field`, `*p`), or assign a new value in its place")
  for i in countdown(c.scopes.high, 0):
    if root.sval in c.scopes[i]:
      if c.scopes[i][root.sval].captured:
        badAt(e.loc, "an `own` value cannot be captured by a closure", "pass what the closure needs another way")
      if c.loops > c.scopes[i][root.sval].loopDepth:
        badAt(e.loc, "`" & root.sval & "` is moved inside a loop, so the next iteration would use a moved value",
              "create a new value in each iteration, or move it after the loop")
      c.scopes[i][root.sval].moved = true
      break
  IExpr(kind: ieTake, ty: e.ty, args: @[e], loc: e.loc, owned: true)

proc moveSnap(c: Ctx): seq[(int, string)] =
  ## Which `own` variables are moved right now, so the two arms of a branch can start from the same state.
  for i, sc in c.scopes:
    for name, info in sc:
      if info.moved: result.add (i, name)

proc setMoves(c: Ctx, snap: seq[(int, string)]) =
  for i in 0 ..< c.scopes.len:
    for name in toSeq(c.scopes[i].keys): c.scopes[i][name].moved = false
  for (i, name) in snap:
    if i < c.scopes.len and name in c.scopes[i]: c.scopes[i][name].moved = true

proc own(c: Ctx, e: IExpr): IExpr =
  ## The value as something the receiver owns: a borrowed counted value gets one more reference.
  if e.owned or not needsRc(e.ty) or e.ty.kind == tyVoid: return e
  if movesOnly(e.ty): return takeOwn(c, e)
  IExpr(kind: ieRetain, ty: e.ty, args: @[e], loc: e.loc, owned: true)

proc hoistOwned(c: Ctx, e: IExpr, tmp = ""): IExpr =
  ## An owned value used where it is only read: park it in a temporary released with its scope.
  if not e.owned: return e
  let t = if tmp.len > 0: tmp else: newTmpName(c)
  emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = e))
  track(c, t, e.ty)
  varRef(t, e.ty, e.loc)

proc settle(c: Ctx, e: IExpr): IExpr =
  ## Evaluate `e` now, into a temporary, before scope-end releases can invalidate what it reads.
  ## A counted result is handed on as an owned temporary (not released with the scope).
  if e.kind in {ieNone, ieInt, ieFloat, ieBool, ieStr, ieNull} or e.ty.kind == tyVoid: return e
  let t = newTmpName(c)
  let v = own(c, e)
  emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = v))
  result = varRef(t, e.ty, e.loc)
  result.owned = needsRc(e.ty)

proc isGlobalVar(c: Ctx, name: string): bool =
  ## Does `name` mean a top-level variable here (not a local that happens to share its name)?
  for i in countdown(c.scopes.high, 0):
    if name in c.scopes[i]: return c.scopes[i][name].global
  false

proc holdArg(c: Ctx, e: IExpr): IExpr =
  ## A reference of our own to `e` for the duration of the call (released with the scope).
  let t = newTmpName(c)
  emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = own(c, e)))
  track(c, t, e.ty)
  result = varRef(t, e.ty, e.loc)
  result.at = c.outp.len + 1

proc rootVarName(e: IExpr): string =
  ## The variable a place (`x`, `x.f`, `x[i]`, `*x`) is part of, or "".
  var x = e
  while x.kind in {ieField, ieArrAt, ieIndex, ieDeref, ieVarField} and x.args.len > 0: x = x.args[0]
  if x.kind == ieVar: x.sval else: ""

proc stableArg(c: Ctx, e: IExpr): IExpr =
  ## A counted argument that is not a plain local variable (a field or a global, say) could be released by the very
  ## call it is passed to; hold a reference of our own for the call. A local is safe: only this function assigns it.
  if not needsRc(e.ty) or e.kind == ieNull or (e.kind == ieVar and not isGlobalVar(c, e.sval)) or movesOnly(e.ty): return e
  holdArg(c, e)

proc emitReturn(c: Ctx, l: Loc, v: IExpr) =
  ## Return `v` (nil: nothing). The value is evaluated first, then every counted local of every
  ## open scope is released, then the function returns. `return x` of a counted local hands its
  ## reference over instead of retaining a second one.
  var skip = ""
  var rv = v
  if not v.isNil:
    if v.kind == ieVar and needsRc(v.ty) and not v.owned:
      for f in c.frames:
        for it in f:
          if it.name == v.sval: skip = it.name
    if skip.len == 0: rv = own(c, v)
  var pending = false
  for f in c.frames:
    for it in f:
      if it.name != skip or it.code.len > 0: pending = true     # deferred code is pending too: its name is "", which is also `skip` when the value is not a variable
  if not v.isNil and pending and rv.kind notin {ieInt, ieFloat, ieBool, ieStr, ieNull}:
    let t = newTmpName(c)
    emit(c, stmt(isVar, l, name = t, ty = rv.ty, a = rv))
    rv = varRef(t, rv.ty, l)
  for i in countdown(c.frames.high, 0): c.outp.add releaseStmts(c.frames[i], l, skip)
  emit(c, stmt(isReturn, l, a = rv))

proc pendingReleases(c: Ctx, fromFrame: int): bool =
  for i in fromFrame ..< c.frames.len:
    if c.frames[i].len > 0: return true

proc lookup(c: Ctx, name: string, info: var VarInfo): bool =
  for i in countdown(c.scopes.high, 0):
    if name in c.scopes[i]:
      info = c.scopes[i][name]
      if info.global: return true
      var at = i
      # a lambda that uses a variable from outside it takes a copy: record it, and make the
      # name resolve to that copy inside (outermost lambda first, so nesting works)
      for cx in c.captures:
        if at < cx.base:
          let v = info.ty
          let k = cx.caps.len
          cx.caps.add (name, v)
          let env = IExpr(kind: ieEnvField, ty: v, sval: $k, loc: Loc())
          cx.envRefs.add env
          cx.entry.add stmt(isVar, Loc(), name = name, ty = v,
                            a = (if needsRc(v): IExpr(kind: ieRetain, ty: v, args: @[env], owned: true) else: env))
          if needsRc(v): c.frames[cx.frame].add (name, v, newSeq[IStmt]())
          info = VarInfo(ty: v, mut: false, captured: true)
          c.scopes[cx.base][name] = info
          at = cx.base
      return true
  false

proc reserved(n: Node, name: string) =
  if name == "__init_globals": return               # the compiler's own function (see `lowerModule`)
  if name.startsWith("tx_") or name.startsWith("__"):
    bad(n, "names starting with `tx_` or `__` are reserved for the compiler")

proc declare(c: Ctx, n: Node, name: string, ty: Ty, mut: bool) =
  reserved(n, name)
  if c.scopes.len - 1 == c.paramScope + 1 and name in c.scopes[c.paramScope] and c.paramScope > 0:
    # the body's top level and the parameters are one block in C, so the same name twice would not compile
    bad(n, "`" & name & "` is already declared in this scope", "a local cannot reuse the name of a parameter; pick another name")
  if name in c.scopes[^1]:
    if name in c.replSeeded: c.replSeeded.excl name
    else: bad(n, "`" & name & "` is already declared in this scope")
  c.scopes[^1][name] = VarInfo(ty: ty, mut: mut, loopDepth: c.loops)


proc typeOf(c: Ctx, n: Node): Ty
proc instantiateType(c: Ctx, at: Node, gname: string, args: seq[Ty]): Ty

proc typeOf(c: Ctx, n: Node): Ty =
  if n.kind == nkTyPtr: return ptrTo(typeOf(c, n.kids[0]))
  if n.kind == nkTyNullable:
    let inner = typeOf(c, n.kids[0])
    if inner.kind != tyClass: bad(n, "only classes can be nullable (`" & inner.name & "?`)",
                                  "pointers can already be NULL; values cannot")
    return nullableOf(inner, true)
  if n.kind == nkTyGeneric:
    if n.kids[0].kind == nkName and n.kids[0].text in c.generics:
      var args: seq[Ty]
      for k in n.kids[1 .. ^1]: args.add typeOf(c, k)
      return instantiateType(c, n, n.kids[0].text, args)
    if n.kids[0].kind == nkName and n.kids[0].text == "weak" and n.kids.len == 2:
      let cls = typeOf(c, n.kids[1])
      if cls.kind != tyClass or cls.nullable:
        bad(n.kids[1], "`weak[T]` needs a class, found " & cls.name, "only class objects are counted, so only they can be weakly referenced")
      return Ty(kind: tyWeak, elem: cls)
    if n.kids[0].kind == nkName and n.kids[0].text == "own" and n.kids.len == 2:
      let el = typeOf(c, n.kids[1])
      if el.kind notin {tyStruct, tyEnum} or el.cname.len > 0 or el.opaque:
        bad(n.kids[1], "`own[T]` needs a struct or enum, found " & el.name,
            (if el.kind == tyClass: "a class is already a shared heap object: use `" & el.name & "`" else: "it puts a value on the heap with a single owner"))
      return Ty(kind: tyOwn, elem: el)
    if n.kids[0].kind != nkName or n.kids[0].text != "array" or n.kids.len != 2:
      unsupported(n, "generic types other than `array[T]`, `weak[T]`, `own[T]` and your own")
    let el = typeOf(c, n.kids[1])
    if el.kind == tyVoid: bad(n.kids[1], "an array of void makes no sense")
    return Ty(kind: tyArray, elem: el)
  if n.kind == nkTyFn:
    result = Ty(kind: (if n.text == "fnptr": tyFn else: tyClosure), ret: tVoid)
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
  if n.text in c.tp: return c.tp[n.text]
  if n.text in c.generics:
    bad(n, "`" & n.text & "` needs type arguments", "write " & n.text & "[" & c.generics[n.text].tparams.join(", ") & "] with real types")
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
proc exprRaw(c: Ctx, n: Node, hint: Ty = nil): IExpr
proc userOp(c: Ctx, n: Node, op: string, a: IExpr, b: IExpr = nil): IExpr
proc isUserTy(t: Ty): bool = t.kind in {tyStruct, tyClass, tyEnum}
proc isSpread(n: Node): bool = n.kind == nkUnary and n.text == "..."
proc arrayOp(c: Ctx, n: Node, op: string, a, b: IExpr): IExpr
proc matchExpr(c: Ctx, n: Node, hint: Ty): IExpr
proc propagateExpr(c: Ctx, n: Node): IExpr
proc lambdaExpr(c: Ctx, n: Node, hint: Ty): IExpr
proc synth(src: string, at: Node): Node
proc fnRefClosure(c: Ctx, n: Node, name: string, want: Ty): IExpr
proc ownedExpr(c: Ctx, n: Node, hint: Ty = nil): IExpr
proc stmt(c: Ctx, n: Node)

proc variantIndex(t: Ty, name: string): int =
  for i, v in t.variants:
    if v.name == name: return i
  -1

proc isEnumName(c: Ctx, n: Node): bool =
  ## Is `n` the name of an enum type (not shadowed by a variable)?
  if n.kind != nkName or n.text notin c.structs or c.structs[n.text].kind != tyEnum: return false
  for sc in c.scopes:
    if n.text in sc: return false
  true

proc isShadowed(c: Ctx, name: string): bool =
  for sc in c.scopes:
    if name in sc: return true
  false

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

proc condOf(c: Ctx, e0: IExpr, n: Node, before: int): IExpr =
  var e = e0
  let l = e.loc
  if c.frames[^1].len > before and e.kind notin {ieInt, ieBool}:
    # the value reads temporaries that are released with this scope: evaluate it now
    let t = newTmpName(c)
    emit(c, stmt(isVar, l, name = t, ty = e.ty, a = e))
    e = varRef(t, e.ty, l)
  case e.ty.kind
  of tyBool: e
  of tyClass:
    if not e.ty.nullable:
      bad(n, "a " & e.ty.name & " is never NULL, so it cannot be a condition",
          "declare it `" & e.ty.name & "?` if it can be NULL")
    binary(opNe, tBool, e, nullLit(e.ty, l), l)
  of tyInt: binary(opNe, tBool, e, intLit(e.ty, 0, l), l)
  of tyFloat: binary(opNe, tBool, e, floatLit(e.ty, 0.0, l), l)
  of tyPtr, tyFn: binary(opNe, tBool, e, nullLit(e.ty, l), l)
  else:
    bad(n, "a " & e.ty.name & " cannot be used as a condition",
        "conditions are bool, numbers (0 is false) or pointers, as in C")

proc cond(c: Ctx, n: Node): IExpr =
  let before = c.frames[^1].len
  condOf(c, expr(c, n), n, before)

proc assignTo(name: string, ty: Ty, v: IExpr, loc: Loc): IStmt =
  stmt(isAssign, loc, a = varRef(name, ty, loc), b = v)

proc mismatch(n: Node, what: string, want, got: Ty) {.noreturn.} =
  bad(n, what & ": expected " & want.name & ", found " & got.name,
      (if want.isNumeric and got.isNumeric: "convert explicitly with `as " & want.name & "`" else: ""))

proc keepEffect(c: Ctx, e: IExpr) =
  ## Evaluate an expression statement. Pure leaves vanish; anything else is kept
  ## because a checked operation can abort. An owned result nobody takes is released.
  if e.owned and needsRc(e.ty):
    emit(c, stmt(isRelease, e.loc, a = e))
    return
  if e.kind in {ieNone, ieVar, ieInt, ieFloat, ieBool, ieStr}: return
  emit(c, stmt(isExpr, e.loc, a = e))

proc coerce(e: IExpr, want: Ty): IExpr =
  ## `e` as a `want`, or nil. The only conversions texel makes by itself are a class `T` to `T?`
  ## and, as in C, a pointer to `void*`.
  if e.ty == want: return e
  if want.kind == tyPtr and want.elem.kind == tyVoid and e.ty.kind == tyPtr:
    # as in C, any object pointer converts to `void*` by itself
    new(result)
    result[] = e[]
    result.ty = castTo(want, e, e.loc).ty
    return
  if want.kind == tyWeak and e.kind == ieNull:
    new(result)
    result[] = e[]
    result.ty = want
    return
  if want.kind == tyClass and e.ty.kind == tyClass and want.sname == e.ty.sname and
     want.nullable and not e.ty.nullable:
    new(result)
    result[] = e[]
    result.ty = want
    return
  if want.kind == tyClass and e.ty.kind == tyClass and want.sname != e.ty.sname and
     (want.nullable or not e.ty.nullable) and isSubclass(e.ty, want):
    # a derived class where its base class is expected: the same object, seen as the base
    return IExpr(kind: ieCast, ty: want, args: @[e], loc: e.loc, owned: e.owned, at: e.at)
  nil

proc meet(a, b: Ty): Ty =
  ## The type two branches agree on, or nil.
  if a == b: return a
  if a.kind == tyClass and b.kind == tyClass:
    let anc = commonClass(a, b)
    if anc.isNil: return nil
    return nullableOf(anc, a.nullable or b.nullable or a.sname == b.sname)
  nil

type Frame = seq[FrameItem]

proc finishSelect(c: Ctx, n: Node, cnd: IExpr, tS: seq[IStmt], tV: IExpr, tI: Frame,
                  eS: seq[IStmt], eV: IExpr, eI: Frame): IExpr =
  ## Join two branches. Each branch's temporaries are released after its value has been stored.
  let l = cnd.loc
  let tRel = releaseStmts(tI, l)
  let eRel = releaseStmts(eI, l)
  if tV.ty.kind == tyVoid or eV.ty.kind == tyVoid:
    if tV.ty.kind != eV.ty.kind:
      bad(n, "one branch has a value and the other does not")
    # a void value is usually a call: it must still run (before the branch's temporaries are released)
    let tx = capture(c):
      keepEffect(c, tV)
    let ex = capture(c):
      keepEffect(c, eV)
    emit(c, stmt(isIf, l, a = cnd, body = tS & tx & tRel, els = eS & ex & eRel))
    return voidExpr()
  let rt = meet(tV.ty, eV.ty)
  if rt.isNil:
    bad(n, "the branches have different types: " & tV.ty.name & " and " & eV.ty.name,
        (if tV.ty.isNumeric and eV.ty.isNumeric: "convert one with `as`" else: ""))
  let a = coerce(tV, rt)
  let b = coerce(eV, rt)
  if tS.len == 0 and eS.len == 0 and tRel.len == 0 and eRel.len == 0 and not a.owned and not b.owned:
    return select(rt, cnd, a, b, l)
  let tmp = newTmpName(c)
  emit(c, stmt(isVar, l, name = tmp, ty = rt))
  emit(c, stmt(isIf, l, a = cnd,
               body = tS & assignTo(tmp, rt, own(c, a), l) & tRel,
               els = eS & assignTo(tmp, rt, own(c, b), l) & eRel))
  result = varRef(tmp, rt, l)
  result.owned = needsRc(rt)        # the temporary's reference goes to whoever uses the value

proc blockValue(c: Ctx, n: Node, hint: Ty): IExpr

proc valueOf(c: Ctx, n: Node, hint: Ty): tuple[stmts: seq[IStmt], val: IExpr, items: Frame] =
  var v: IExpr
  var items: Frame
  let s = captureOpen(c, items):
    v = (if n.kind == nkBlock: blockValue(c, n, hint) else: exprRaw(c, n, hint))
  (s, v, items)

proc ifExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let cnd = cond(c, n.kids[0])
  let m0 = moveSnap(c)
  let (tS, tV, tI) = valueOf(c, n.kids[1], hint)
  let m1 = moveSnap(c)
  if n.kids[2].kind == nkEmpty:
    var extraItems: Frame = tI
    let extra = capture(c):
      keepEffect(c, tV)
    emit(c, stmt(isIf, cnd.loc, a = cnd, body = tS & extra & releaseStmts(extraItems, cnd.loc)))
    return voidExpr()
  setMoves(c, m0)
  let (eS, eV, eI) = valueOf(c, n.kids[2], hint)
  setMoves(c, m1 & moveSnap(c))
  finishSelect(c, n, cnd, tS, tV, tI, eS, eV, eI)

proc hasCall(e: IExpr): bool =
  if e.kind in {ieCall, ieBuiltin, ieCCall, ieCallPtr, ieNew}: return true
  for a in e.args:
    if hasCall(a): return true

proc readsMemory(e: IExpr): bool =
  ## Does the value depend on something a call could change: a field, an element, a pointee?
  if e.isNil: return false
  if e.kind in {ieField, ieDeref, ieIndex, ieArrAt, ieVarField}: return true
  for a in e.args:
    if readsMemory(a): return true
  false

proc varsRead(e: IExpr, into: var seq[string]) =
  if e.isNil: return
  if e.kind == ieVar: into.add e.sval
  for a in e.args: varsRead(a, into)

proc addressTaken(e: IExpr, names: seq[string]): bool =
  ## Does `e` pass the address of one of these variables (to a `var` parameter, say)?
  if e.isNil: return false
  if e.kind == ieAddr:
    var root = e.args[0]
    while root.kind in {ieField, ieIndex, ieArrAt, ieDeref} and root.args.len > 0: root = root.args[0]
    if root.kind == ieVar and root.sval in names: return true
  for a in e.args:
    if addressTaken(a, names): return true
  false

proc sequenced(c: Ctx, es: var seq[IExpr], ordered = false) =
  ## `ordered`: the C expression built from these already evaluates them in order (a comma
  ## expression), so only statements emitted by later operands matter.
  ## C leaves the order of evaluation of operands and arguments unspecified; texel
  ## defines it as left to right. When two or more operands contain a call, move
  ## every non-constant operand into a temporary, in order.
  ## A later operand may also have emitted statements of its own (a ternary, an interpolation);
  ## an earlier operand's temporary goes where that operand was finished, before them.
  var calls = 0
  var maxAt = 0
  var allKnown = true
  for e in es:
    if hasCall(e): inc calls
    if e.at == 0: allKnown = false
    maxAt = max(maxAt, e.at)
  const consts = {ieInt, ieFloat, ieBool, ieStr, ieNull}
  var need = newSeq[bool](es.len)
  var any = false
  for i, e in es:
    need[i] = e.kind notin consts and ((calls >= 2 and not ordered) or (allKnown and e.at < maxAt and e.kind != ieVar))
    if not need[i] and not ordered and e.kind notin consts and i < es.high:
      # a later call may change what this operand reads (a field, or a variable passed to a `var` parameter)
      var laterCall = false
      var vars: seq[string]
      varsRead(e, vars)
      var viaVar = false
      for j in i + 1 .. es.high:
        if hasCall(es[j]):
          laterCall = true
          if addressTaken(es[j], vars): viaVar = true
      need[i] = laterCall and (readsMemory(e) or viaVar)
    any = any or need[i]
  if not any: return
  for i in countdown(es.high, 0):
    if not need[i]: continue
    let e = es[i]
    let t = newTmp(c)
    let s = stmt(isVar, e.loc, name = t, ty = e.ty, a = e)
    if allKnown: c.outp.insert(s, min(e.at - 1, c.outp.len)) else: emit(c, s)
    let wasOwned = e.owned            # the temporary now carries the reference to whoever uses it
    es[i] = varRef(t, e.ty, e.loc)
    es[i].owned = wasOwned

proc binPair(c: Ctx, n: Node, op: string, a, b: IExpr): IExpr =
  ## Type-check `a <op> b` for already lowered operands and build the IR node.
  let l = locOf(c, n)
  const table = {"+": opAdd, "-": opSub, "*": opMul, "/": opDiv, "%": opMod, "+%": opWAdd,
                 "-%": opWSub, "*%": opWMul, "+|": opSAdd, "-|": opSSub, "*|": opSMul, "<<": opShl, ">>": opShr, "&": opAnd, "|": opOr,
                 "^": opXor, "==": opEq, "!=": opNe, "<": opLt, "<=": opLe, ">": opGt,
                 ">=": opGe}.toTable
  if op notin table: unsupported(n, "the operator `" & op & "`")
  if isUserTy(a.ty) or isUserTy(b.ty):
    let r = userOp(c, n, op, a, b)
    if not r.isNil: return r
    if op == "!=":                           # `a != b` is `!(a == b)` when only `==` is defined
      let eq = userOp(c, n, "==", a, b)
      if not eq.isNil: return unary(uoNot, tBool, eq, l)
  if a.ty.kind == tyArray or b.ty.kind == tyArray:
    let r = arrayOp(c, n, op, a, b)
    if not r.isNil: return r
  let o = table[op]
  let isShift = o in {opShl, opShr}
  var a = a
  var b = b
  if a.ty.kind == tyClass and b.ty.kind == tyClass and a.ty.sname == b.ty.sname and
     a.ty.nullable != b.ty.nullable:
    a = coerce(a, nullableOf(a.ty, true))
    b = coerce(b, nullableOf(b.ty, true))
  if not isShift and not (a.ty == b.ty):
    bad(n, "mismatched types for `" & op & "`: " & a.ty.name & " and " & b.ty.name,
        (if a.ty.isNumeric and b.ty.isNumeric: "texel does no implicit conversions; use `as`"
         elif isUserTy(a.ty) or isUserTy(b.ty): "define it with `fn " & op & "(a: " & a.ty.name & ", b: " & b.ty.name & "): ...`"
         else: ""))
  let t = a.ty
  if t.kind == tyStr:
    case o
    of opEq: return IExpr(kind: ieBuiltin, builtin: bStrEq, ty: tBool, args: @[a, b], loc: l)
    of opNe: return unary(uoNot, tBool, IExpr(kind: ieBuiltin, builtin: bStrEq, ty: tBool, args: @[a, b], loc: l), l)
    of opAdd: return IExpr(kind: ieBuiltin, builtin: bStrCat, ty: tStr, args: @[a, b], loc: l, owned: true)
    of opLt, opLe, opGt, opGe:
      # byte order, like strcmp
      let cmp = IExpr(kind: ieBuiltin, builtin: bStrCmp, ty: intTy(32, true), args: @[a, b], loc: l)
      return binary(o, tBool, cmp, IExpr(kind: ieInt, ty: intTy(32, true), ival: 0, loc: l), l)
    else: bad(n, "the operator `" & op & "` cannot be applied to str",
              "strings can be compared with `==`, `<` and the like, and joined with `+`")
  var okTypes = false
  case o
  of opAdd, opSub, opMul, opDiv: okTypes = t.isNumeric
  of opMod, opWAdd, opWSub, opWMul, opSAdd, opSSub, opSMul, opAnd, opOr, opXor: okTypes = t.isInt
  of opShl, opShr: okTypes = t.isInt and b.ty.isInt
  of opEq, opNe: okTypes = t.isNumeric or t.kind == tyBool or t.isPtr or t.kind == tyFn or t.kind == tyClass or isPlainEnum(t)
  of opLt, opLe, opGt, opGe: okTypes = t.isNumeric
  else: discard
  if not okTypes:
    bad(n, "the operator `" & op & "` cannot be applied to " & t.name &
           (if isShift: " and " & b.ty.name else: ""),
        (if isUserTy(t): "define it with `fn " & op & "(a: " & a.ty.name & ", b: " & b.ty.name & "): ...`" else: ""))
  binary(o, (if o in {opEq, opNe, opLt, opLe, opGt, opGe}: tBool else: t), a, b, l)

proc logical(c: Ctx, n: Node): IExpr =
  let isAnd = n.text == "&&"
  let l = locOf(c, n)
  let a = cond(c, n.kids[0])
  var rv: IExpr
  var items: Frame
  let rs = captureOpen(c, items):
    rv = cond(c, n.kids[1])
  if rs.len == 0 and items.len == 0: return binary((if isAnd: opLAnd else: opLOr), tBool, a, rv, l)
  let tmp = newTmpName(c)
  emit(c, stmt(isVar, l, name = tmp, ty = tBool, a = a))
  let tv = varRef(tmp, tBool, l)
  emit(c, stmt(isIf, l, a = (if isAnd: tv else: unary(uoNot, tBool, tv, l)),
               body = rs & assignTo(tmp, tBool, rv, l) & releaseStmts(items, l)))
  tv

proc fallbackExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  ## `a ?? b` (b when a is NULL, an err or a none) and `a ?: b` (b when a is false or zero).
  let l = locOf(c, n)
  var a = exprRaw(c, n.kids[0])
  if a.ty.kind == tyVoid: bad(n.kids[0], "this expression has no value")
  if a.kind != ieVar:
    let t = newTmpName(c)
    emit(c, stmt(isVar, l, name = t, ty = a.ty, a = own(c, a)))
    track(c, t, a.ty)
    a = varRef(t, a.ty, l)
  var test: IExpr
  var thenV: IExpr
  if n.text == "?:":
    test = condOf(c, a, n.kids[0], c.frames[^1].len)
    thenV = a
  elif a.ty.kind == tyClass and a.ty.nullable:
    test = binary(opNe, tBool, a, nullLit(a.ty, l), l)
    thenV = a
    thenV = IExpr(kind: ieNullCheck, ty: nullableOf(a.ty, false), args: @[a], loc: l)
  elif a.ty.kind == tyEnum and a.ty.gname in ["Result", "Option"]:
    let okName = if a.ty.gname == "Result": "ok" else: "some"
    let vi = variantIndex(a.ty, okName)
    test = binary(opEq, tBool, IExpr(kind: ieTagOf, ty: intTy(32, true), args: @[a], loc: l),
                  intLit(intTy(32, true), int64(vi), l), l)
    if a.ty.variants[vi].fields.len == 0:
      bad(n, "`??` needs a value to fall back from; this " & a.ty.name & " holds nothing")
    let f = a.ty.variants[vi].fields[0]
    thenV = IExpr(kind: ieVarField, ty: f.ty, ival: int64(vi), sval: f.name, args: @[a], loc: l)
  else:
    bad(n, "`" & n.text & "` cannot be applied to " & a.ty.name,
        (if n.text == "??": "`??` works on nullable classes (`T?`), Result and Option" else: ""))
  var tS: seq[IStmt]
  var tI: Frame
  tS = captureOpen(c, tI):
    discard
  let want = (if thenV.ty.kind == tyClass: thenV.ty else: thenV.ty)
  let (eS, eV, eI) = valueOf(c, n.kids[1], want)
  finishSelect(c, n, test, tS, thenV, tI, eS, eV, eI)

proc hasPlaceholder(n: Node): bool =
  if n.kind == nkName and n.text == "_": return true
  if n.kind == nkLambda: return false
  for k in n.kids:
    if hasPlaceholder(k): return true

proc substPlaceholder(n: Node, name: string): Node =
  if n.kind == nkName and n.text == "_": return newNode(nkName, n.lo, n.hi, name)
  if n.kind == nkLambda or n.kids.len == 0: return n
  result = Node(kind: n.kind, text: n.text, lo: n.lo, hi: n.hi, flags: n.flags, tparams: n.tparams)
  for k in n.kids: result.kids.add substPlaceholder(k, name)

proc pipeExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  ## `x |> f(a)` is `f(x, a)`; `x |> f` is `f(x)`; `x |> g(a, _)` or `x |> _ * 2` put x where `_` is.
  let lhs = n.kids[0]
  let rhs = n.kids[1]
  if hasPlaceholder(rhs):
    let v = exprRaw(c, lhs)
    if v.ty.kind == tyVoid: bad(lhs, "this expression has no value to pipe")
    inc c.tmpN
    let name = "tx_pipe" & $c.tmpN
    emit(c, stmt(isVar, locOf(c, n), name = name, ty = v.ty, a = own(c, v)))
    track(c, name, v.ty)
    c.scopes[^1][name] = VarInfo(ty: v.ty, mut: false)
    return exprRaw(c, substPlaceholder(rhs, name), hint)
  var call: Node
  case rhs.kind
  of nkCall: call = Node(kind: nkCall, lo: rhs.lo, hi: rhs.hi, kids: @[rhs.kids[0], lhs] & rhs.kids[1 .. ^1])
  of nkName, nkField: call = Node(kind: nkCall, lo: rhs.lo, hi: rhs.hi, kids: @[rhs, lhs])
  else: bad(rhs, "the right side of `|>` must be a function or a call", "write `x |> f(...)` or use `_` for the piped value")
  exprRaw(c, call, hint)

proc binaryExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let op = n.text
  if op in ["&&", "||"]: return logical(c, n)
  if op == "|>": return pipeExpr(c, n, hint)
  if op in ["??", "?:"]: return fallbackExpr(c, n, hint)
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
  of ieVar, ieDeref, ieIndex, ieArrAt: true
  of ieField: e.args[0].ty.kind == tyClass or isLvalue(e.args[0])
  else: false

proc isPure(e: IExpr): bool =
  ## No side effects and no checked operation: safe to evaluate twice.
  case e.kind
  of ieVar, ieInt: true
  of ieField, ieDeref: isPure(e.args[0])
  of ieIndex: isPure(e.args[0]) and isPure(e.args[1])
  else: false

proc checkMutable(c: Ctx, e: IExpr, at: Node) =
  ## May the place `e` be changed? Variables must be `var`; a struct inside is as mutable as its
  ## owner; anything reached through a class reference or a raw pointer is always mutable.
  var info: VarInfo
  case e.kind
  of ieVar:
    if lookup(c, e.sval, info) and not info.mut:
      bad(at, "cannot assign to `" & e.sval & "`, which is not mutable",
          (if e.sval == "self": "write `var self` to let this method change the struct"
           elif info.captured: "a closure works on a copy of what it captures; share state through a class or an array"
           else: "declare it with `var`"))
  of ieField:
    if e.args[0].ty.kind != tyClass: checkMutable(c, e.args[0], at)
  of ieDeref:
    if e.args[0].ty.kind == tyOwn: checkMutable(c, e.args[0], at)
    elif e.args[0].kind == ieVar and lookup(c, e.args[0].sval, info) and info.byRef and not info.mut:
      bad(at, "cannot assign to `" & e.args[0].sval & "`, which is not mutable")
  else: discard

proc fieldExpr(c: Ctx, n: Node): IExpr =
  let l = locOf(c, n)
  if n.kind == nkField and n.kids[0].kind == nkName and n.kids[0].text in c.flagSets and n.kids[0].text in c.structs and
     not isShadowed(c, n.kids[0].text):
    # `Perm.Read`: the flag's bit as a value of the flag type
    let names = c.flagSets[n.kids[0].text]
    let bit = names.find(n.text)
    if bit < 0: bad(n, n.kids[0].text & " has no flag `" & n.text & "`", "flags: " & names.join(", "))
    return expr(c, synth(n.kids[0].text & "(bits: " & $(1'u64 shl bit) & "u)", n))
  if n.kind == nkField and isEnumName(c, n.kids[0]):
    let et = c.structs[n.kids[0].text]
    let vi = variantIndex(et, n.text)
    if vi < 0: bad(n, et.name & " has no variant `" & n.text & "`", "variants: " & et.variants.mapIt(it.name).join(", "))
    if et.variants[vi].fields.len > 0:
      bad(n, et.name & "." & n.text & " carries values: write " & et.name & "." & n.text & "(...)")
    return IExpr(kind: ieVariantNew, ty: et, ival: int64(vi), loc: l)
  var obj = expr(c, n.kids[0])
  if n.kind == nkArrow:
    if obj.ty.kind == tyClass: bad(n, "`->` is for raw pointers; use `.` on a class")
    if not (obj.ty.isPtr and obj.ty.elem.kind == tyStruct):
      bad(n, "`->` needs a pointer to a struct, found " & obj.ty.name, "use `.` on a struct value")
    needUnsafe(c, n, "following a pointer")
    obj = deref(obj, l)
  elif obj.ty.isPtr:
    bad(n, "this is a " & obj.ty.name & "; use `->` to reach its fields")
  if obj.ty.kind == tyArray and n.text == "ptr":
    needUnsafe(c, n, "taking the address of an array's elements")
    return IExpr(kind: ieBuiltin, builtin: bArrPtr, ty: ptrTo(obj.ty.elem), args: @[obj], loc: l)
  if obj.ty.kind == tyArray and n.text == "len":
    return IExpr(kind: ieBuiltin, builtin: bArrLen, ty: sizeTy(c.target), args: @[obj], loc: l)
  if obj.ty.kind == tyStr and n.text == "len":
    return IExpr(kind: ieBuiltin, builtin: bStrLen, ty: sizeTy(c.target), args: @[obj], loc: l)
  if obj.ty.kind == tyOwn: obj = deref(obj, l)
  if obj.ty.kind == tyClass:
    if obj.ty.nullable:
      obj = IExpr(kind: ieNullCheck, ty: nullableOf(obj.ty, false), args: @[obj], loc: l)
  elif obj.ty.kind == tyWeak:
    bad(n, "a " & obj.ty.name & " has no fields", "call `.get()` first: it gives the object, or NULL if it is gone")
  elif obj.ty.kind != tyStruct: bad(n, "a " & obj.ty.name & " has no fields")
  for (fname, fty) in fieldList(obj.ty):
    if fname == n.text: return field(obj, fname, fty, l)
  bad(n, obj.ty.name & " has no field `" & n.text & "`")

proc isMap(t: Ty): bool = t.kind == tyClass and not t.nullable and t.gname == "Map"

proc parkName(c: Ctx, e: IExpr, lo, hi: int): Node =
  ## A name for a lowered value, so synthesized syntax can mention it: the variable itself, or a
  ## temporary that lives to the end of the scope.
  var known: VarInfo
  if e.kind == ieVar and lookup(c, e.sval, known): return newNode(nkName, lo, hi, e.sval)   # (a compiler temporary has no scope entry)
  let t = newTmpName(c)
  emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = own(c, e)))
  track(c, t, e.ty)
  c.scopes[^1][t] = VarInfo(ty: e.ty, mut: false)
  newNode(nkName, lo, hi, t)

proc methodNode(obj: Node, meth: string, args: seq[Node], at: Node): Node =
  newNode(nkCall, at.lo, at.hi, "", @[newNode(nkField, at.lo, at.hi, meth, @[obj])] & args)

proc setSpan(n: Node, lo, hi: int) =
  n.lo = lo
  n.hi = hi
  for k in n.kids: setSpan(k, lo, hi)

proc synth(src: string, at: Node): Node =
  ## A small piece of syntax written as text, with the position of `at` (for error messages).
  let m = parseModule(src & "\n")
  result = m.kids[0]
  setSpan(result, at.lo, at.hi)

proc arrayOp(c: Ctx, n: Node, op: string, a, b: IExpr): IExpr =
  ## Odin-style array arithmetic: `[1, 2] + [3, 4]` is `[4, 6]` (same length, or it aborts), `xs * 2` and
  ## `2 * xs` apply the operator to every element, `==` compares lengths and elements. All of it is the
  ## prelude's `zip_with`, `map` and `array_eq` with a lambda written here.
  const elementwise = ["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "+%", "-%", "*%", "+|", "-|", "*|"]
  let na = parkName(c, a, n.lo, n.hi)
  let nb = parkName(c, b, n.lo, n.hi)
  let both = a.ty.kind == tyArray and b.ty.kind == tyArray
  if op in ["==", "!="]:
    if not (both and a.ty == b.ty): return nil
    let eq = exprRaw(c, newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "array_eq"), na, nb]))
    return (if op == "==": eq else: unary(uoNot, tBool, eq, locOf(c, n)))
  if op notin elementwise: return nil
  var call: Node
  if both:
    if not (a.ty == b.ty): return nil
    call = newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "zip_with"), na, nb, synth("fn(x, y) x " & op & " y", n)])
  elif a.ty.kind == tyArray and b.ty == a.ty.elem:
    call = newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "map"), na, synth("fn(x) x " & op & " " & nb.text, n)])
  elif b.ty.kind == tyArray and a.ty == b.ty.elem:
    call = newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "map"), nb, synth("fn(x) " & na.text & " " & op & " x", n)])
  else: return nil
  result = exprRaw(c, call)

proc spreadArray(c: Ctx, n: Node, hint: Ty): IExpr =
  ## `[a, ...xs, b]`: a new array holding a, then every element of xs, then b.
  let l = locOf(c, n)
  var want: Ty = nil
  if hint != nil and hint.kind == tyArray: want = hint.elem
  var pieces: seq[tuple[spread: bool, name: Node]]
  for i, k in n.kids:
    if isSpread(k):
      let e = expr(c, k.kids[0], (if want.isNil: nil else: Ty(kind: tyArray, elem: want)))
      if e.ty.kind != tyArray: bad(k, "`...` needs an array here, found " & e.ty.name)
      if want.isNil: want = e.ty.elem
      elif not (want == e.ty.elem): mismatch(k, "the spread array's elements", want, e.ty.elem)
      pieces.add (true, parkName(c, e, k.lo, k.hi))
    else:
      let v0 = expr(c, k, want)
      if want.isNil: want = v0.ty
      if v0.ty.kind == tyVoid: bad(k, "this expression has no value")
      let v = coerce(v0, want)
      if v.isNil: mismatch(k, "array element " & $(i + 1), want, v0.ty)
      pieces.add (false, parkName(c, v, k.lo, k.hi))
  if want.isNil: bad(n, "an empty array needs a type", "write `let a: array[int] = []`")
  let arrTy = Ty(kind: tyArray, elem: want)
  let t = newTmpName(c)
  emit(c, stmt(isVar, l, name = t, ty = arrTy, a = IExpr(kind: ieArrayLit, ty: arrTy, loc: l, owned: true)))
  track(c, t, arrTy)
  c.scopes[^1][t] = VarInfo(ty: arrTy, mut: false)
  let res = newNode(nkName, n.lo, n.hi, t)
  for p in pieces:
    let call = (if p.spread: newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "extend"), res, p.name])
                else: methodNode(res, "push", @[p.name], n))
    emit(c, stmt(isExpr, l, a = exprRaw(c, call)))
  exprRaw(c, res)

proc indexExpr(c: Ctx, n: Node, pre: IExpr = nil): IExpr =
  let l = locOf(c, n)
  let base = (if pre.isNil: expr(c, n.kids[0]) else: pre)
  if isMap(base.ty):                     # m[k] is m.at(k)
    let key = expr(c, n.kids[1], base.ty.targs[0])
    let nm = parkName(c, base, n.kids[0].lo, n.kids[0].hi)
    return exprRaw(c, methodNode(nm, "at", @[parkName(c, key, n.kids[1].lo, n.kids[1].hi)], n))
  if base.ty.kind == tyArray:
    let i = expr(c, n.kids[1])
    if not i.ty.isInt: bad(n.kids[1], "an index must be an integer, found " & i.ty.name)
    let wide = (if i.ty.bits == 64 and i.ty.signed: i else: castTo(intTy(64, true), i, l))
    return IExpr(kind: ieArrAt, ty: base.ty.elem, args: @[stableArg(c, base), wide], loc: l)
  if base.ty.kind == tyStr:
    let i = expr(c, n.kids[1])
    if not i.ty.isInt: bad(n.kids[1], "an index must be an integer, found " & i.ty.name)
    let wide = (if i.ty.bits == 64 and i.ty.signed: i else: castTo(intTy(64, true), i, l))
    return IExpr(kind: ieBuiltin, builtin: bStrAt, ty: intTy(8, false), args: @[base, wide], loc: l)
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
    if isUserTy(e.ty):
      let r = userOp(c, n, "-", e)
      if not r.isNil: return r
    if not e.ty.isNumeric: bad(n, "cannot negate a " & e.ty.name)
    unary(uoNeg, e.ty, e, l)
  of "+":
    let e = expr(c, k, hint)
    if not e.ty.isNumeric: bad(n, "unary `+` needs a number")
    e
  of "!": unary(uoNot, tBool, cond(c, k), l)
  of "...": bad(n, "`...` spreads an array inside an array literal, or a struct inside a struct literal",
                  "e.g. `[0, ...xs, 9]` or `Point(...p, x: 5)`; a call cannot take a spread because arrays have no fixed length")
  of "~":
    let e = expr(c, k, hint)
    if isUserTy(e.ty):
      let r = userOp(c, n, "~", e)
      if not r.isNil: return r
    if not e.ty.isInt: bad(n, "`~` needs an integer, found " & e.ty.name)
    unary(uoBitNot, e.ty, e, l)
  of "&":
    needUnsafe(c, n, "taking an address")
    let e = expr(c, k)
    if not isLvalue(e): bad(n, "cannot take the address of this expression")
    addrOf(e, l)
  of "*":
    let e = expr(c, k)
    if e.ty.kind == tyOwn: return deref(e, l)       # an owned block is never NULL or dangling: no `unsafe`
    needUnsafe(c, n, "dereferencing a pointer")
    if not e.ty.isPtr or e.ty.elem.kind == tyVoid: bad(n, "cannot dereference a " & e.ty.name)
    deref(e, l)
  else: unsupported(n, "the prefix operator `" & n.text & "`")

proc relatedClasses(c: Ctx, a, b: Ty): bool =
  ## Could one object belong to both classes/interfaces (closed world: some class derives from or conforms to both)?
  if isSubclass(a, b) or isSubclass(b, a): return true
  for k in c.structs.values:
    if k.kind == tyClass and not k.iface and isSubclass(k, a) and isSubclass(k, b): return true
  false

proc holdForCast(c: Ctx, e: IExpr): IExpr =
  ## A cast only looks at the object; if it is a fresh owned reference, keep it in a temporary so it is
  ## released even when the cast fails or yields NULL.
  if not e.owned: return e
  let t = newTmpName(c)
  emit(c, stmt(isVar, e.loc, name = t, ty = e.ty, a = e))
  track(c, t, e.ty)
  varRef(t, e.ty, e.loc)

proc isExpr(c: Ctx, n: Node): IExpr =
  ## `x is T`: is the object (not NULL) a T, or something derived from / conforming to T?
  let l = locOf(c, n)
  let target = typeOf(c, n.kids[1])
  let e = expr(c, n.kids[0])
  if e.ty.kind != tyClass or target.kind != tyClass:
    bad(n, "`is` asks whether an object belongs to a class or interface, found " & e.ty.name & " is " & target.name)
  if not relatedClasses(c, e.ty, target):
    bad(n, "`" & e.ty.sname & "` can never be a `" & target.sname & "`", "they share no class or interface")
  let held = holdForCast(c, e)
  IExpr(kind: ieIsA, ty: tBool, tyArg: plainClass(target), args: @[held], loc: l)

proc castExpr(c: Ctx, n: Node): IExpr =
  let target = typeOf(c, n.kids[1])
  let e = expr(c, n.kids[0])
  if e.ty.kind == tyClass and target.kind == tyClass and not (e.ty == target):
    let l = locOf(c, n)
    let up = coerce(e, target)             # `T` to `T?`, or a class to its base class or interface
    if up != nil: return up
    if target.sname == e.ty.sname and e.ty.nullable and not target.nullable:
      return IExpr(kind: ieNullCheck, ty: target, args: @[e], loc: l, owned: e.owned)
    if not relatedClasses(c, e.ty, target):
      bad(n, "cannot convert " & e.ty.name & " to " & target.name, "they share no class or interface")
    let held = holdForCast(c, e)
    return IExpr(kind: ieDowncast, ty: target, tyArg: plainClass(target), args: @[held], loc: l)
  # a 64-bit integer is an address, as in C: `p as uint64_t`, `addr as T*` (the interpreter keeps addresses in integers)
  let addrInt = (e.ty.isPtr and target.isInt and target.bits == 64) or (e.ty.isInt and e.ty.bits == 64 and target.isPtr)
  let ok = (e.ty.isNumeric and target.isNumeric) or (e.ty.kind == tyBool and target.isInt) or
           (isPlainEnum(e.ty) and target.isInt) or     # an enum's number, as in C; the other way is not allowed
           (e.ty == target) or (e.ty.isPtr and target.isPtr) or addrInt
  if e.ty.isPtr and target.isPtr: needUnsafe(c, n, "converting a pointer type")
  if addrInt: needUnsafe(c, n, "converting between a pointer and an integer")
  if not ok: bad(n, "cannot convert " & e.ty.name & " to " & target.name)
  if e.ty == target: e else: castTo(target, e, locOf(c, n))

proc writeCall(c: Ctx, e: IExpr, spec: string, n: Node): IExpr

proc arrayWriter(c: Ctx, ty: Ty, n: Node): string =
  ## The name of a generated function that prints an array of this type as `[a, b, c]`.
  var m = ""
  for ch in ty.name:
    m.add (if ch.isAlphaNumeric: ch else: '_')
  result = "tx_wr_" & m
  for f in c.lambdas:
    if f.name == result: return
  let l = Loc(file: c.file, line: 1)
  let v = varRef("v", ty, l)
  c.lambdas.add IFunc(name: result, params: @[("v", ty)], ret: tVoid, loc: l)   # registered first: element types may recurse
  let fn = c.lambdas[^1]
  let sz = sizeTy(c.target)
  let i = varRef("i", sz, l)
  let elem = IExpr(kind: ieArrAt, ty: ty.elem, loc: l, args: @[v, castTo(intTy(64, true), i, l)])
  let sepStmt = stmt(isIf, l, a = binary(opGt, tBool, i, intLit(sz, 0, l), l),
                     body = @[stmt(isExpr, l, a = builtinCall(bWriteStr, @[strLit(", ", l)], l))])
  let loop = stmt(isWhile, l, a = binary(opLt, tBool, i, IExpr(kind: ieBuiltin, builtin: bArrLen, ty: sz, args: @[v], loc: l), l),
                  body = @[sepStmt, stmt(isExpr, l, a = writeCall(c, elem, "", n)),
                           stmt(isAssign, l, a = i, b = binary(opAdd, sz, i, intLit(sz, 1, l), l))])
  fn.body = @[stmt(isExpr, l, a = builtinCall(bWriteStr, @[strLit("[", l)], l)),
              stmt(isVar, l, name = "i", ty = sz, a = intLit(sz, 0, l)), loop,
              stmt(isExpr, l, a = builtinCall(bWriteStr, @[strLit("]", l)], l))]

proc writeCall(c: Ctx, e: IExpr, spec: string, n: Node): IExpr =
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
  of tyArray: call = IExpr(kind: ieCall, ty: tVoid, sval: arrayWriter(c, e.ty, n), args: @[e], loc: l)
  of tyStruct, tyPtr, tyFn, tyClass, tyEnum, tyClosure, tyWeak, tyOwn: bad(n, "a " & e.ty.name & " cannot be printed yet")
  call

proc writeValue(c: Ctx, e: IExpr, spec: string, n: Node) =
  emit(c, stmt(isExpr, e.loc, a = writeCall(c, e, spec, n)))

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

proc cloneNode(n: Node): Node

proc checkArgs(c: Ctx, n: Node, what: string, params: seq[Param], first: int,
               fromArg: int, refs: seq[bool] = @[], ro: seq[bool] = @[], defaults: seq[Node] = @[],
               recv: IExpr = nil): seq[IExpr] =
  ## Lower and type-check call arguments n.kids[fromArg..] against params[first..]. A parameter with a default may be
  ## left out at the end: the default expression is then written at the call, so it sees the caller's names.
  let want = params.len - first
  var argNodes = n.kids[fromArg .. ^1]
  if argNodes.anyIt(it.kind == nkNamedArg):
    # `f(1, c: 3)`: positional arguments first, then parameters by name; a parameter left out takes its default
    var slots = newSeq[Node](want)
    var pos = 0
    var seenNamed = false
    for a in argNodes:
      if a.kind == nkNamedArg:
        seenNamed = true
        var idx = -1
        for k in 0 ..< want:
          if params[first + k].name == a.text: idx = k
        if idx < 0: bad(a, "`" & what & "` has no parameter `" & a.text & "`")
        if not slots[idx].isNil: bad(a, "the argument `" & a.text & "` is given twice")
        slots[idx] = a.kids[0]
      else:
        if seenNamed: bad(a, "a positional argument cannot follow a named one")
        if pos >= want: bad(n, "`" & what & "` takes " & $want & " argument(s), found " & $(n.kids.len - fromArg))
        slots[pos] = a
        inc pos
    for k in 0 ..< want:
      if slots[k].isNil:
        if first + k < defaults.len and not defaults[first + k].isNil: slots[k] = cloneNode(defaults[first + k])
        else: bad(n, "missing the argument `" & params[first + k].name & "` of `" & what & "`")
    argNodes = slots
  var required = want
  while required > 0 and first + required - 1 < defaults.len and not defaults[first + required - 1].isNil: dec required
  if argNodes.len < want and argNodes.len >= required:
    for k in argNodes.len ..< want: argNodes.add cloneNode(defaults[first + k])
  let got = argNodes.len
  if got != want:
    let range = (if required < want: $required & " to " & $want else: $want)
    bad(n, "`" & what & "` takes " & range & " argument(s), found " & $(n.kids.len - fromArg))
  var lent: seq[string]        # variables the callee may assign through a `var` parameter (the receiver of a changing method too)
  if not recv.isNil and recv.kind == ieAddr: lent.add rootVarName(recv.args[0])
  for i in 0 ..< got:
    let an = argNodes[i]
    if an.kind in {nkNamedArg, nkBlock}: unsupported(an, "named and block arguments")
    let pt = params[first + i].ty
    if first + i < refs.len and refs[first + i] and first + i < ro.len and ro[first + i]:
      # `ref` parameter: any value of the type; a place is lent as it is, anything else is held in a temporary
      var v = expr(c, an, pt.elem)
      if v.ty.kind == tyOwn and not (v.ty == pt.elem): v = deref(v, v.loc)
      if not (v.ty == pt.elem):
        let co = coerce(v, pt.elem)
        if co.isNil: mismatch(an, "argument " & $(i + 1) & " of `" & what & "`", pt.elem, v.ty)
        v = co
      if not isLvalue(v):
        let t = newTmpName(c)
        emit(c, stmt(isVar, v.loc, name = t, ty = v.ty, a = own(c, v)))
        track(c, t, v.ty)
        c.scopes[^1][t] = VarInfo(ty: v.ty, mut: false)
        v = varRef(t, v.ty, v.loc)
      result.add addrOf(v, v.loc)
      continue
    if first + i < refs.len and refs[first + i]:
      # `var` parameter: the argument must be a place the callee may change; it is passed by address
      var place = expr(c, an, pt.elem)
      if place.ty.kind == tyOwn and not (place.ty == pt.elem): place = deref(place, place.loc)
      if not isLvalue(place):
        bad(an, "argument " & $(i + 1) & " of `" & what & "` is a `var` parameter",
            "pass a variable, a field or an element that can be changed")
      if not (place.ty == pt.elem): mismatch(an, "argument " & $(i + 1) & " of `" & what & "`", pt.elem, place.ty)
      checkMutable(c, place, an)
      lent.add rootVarName(place)
      result.add addrOf(place, place.loc)
      continue
    let e0 = expr(c, an, pt)
    var e = coerce(e0, pt)
    # an `own[T]` lent to a parameter of type T: the callee gets a copy of the value, the owner keeps the block
    if e.isNil and e0.ty.kind == tyOwn and e0.ty.elem == pt: e = deref(e0, e0.loc)
    if e.isNil: mismatch(an, "argument " & $(i + 1) & " of `" & what & "`", pt, e0.ty)
    # an `own` parameter takes the value over: a variable is moved, a fresh value is passed as it is
    result.add (if movesOnly(pt): own(c, e) else: stableArg(c, e))
  # `f(xs, xs)` with a `var` parameter: the callee may assign `xs` and free what the other parameter lends, so hold it
  if lent.len > 0:
    for i in 0 ..< result.len:
      let a = result[i]
      if a.kind == ieVar and needsRc(a.ty) and not movesOnly(a.ty) and a.sval in lent: result[i] = holdArg(c, a)

proc structLiteral(c: Ctx, n: Node, st: Ty): IExpr =
  let l = locOf(c, n)
  if st.iface: bad(n, "`" & st.sname & "` is an interface: it has no objects of its own",
                   "create an instance of a class that lists `" & st.sname & "` after `<`")
  var vals: seq[IExpr]          # in source order, defaults last
  var idx: seq[int]             # field index of each entry of vals
  var seen = newSeq[bool](fieldList(st).len)
  var base: Node = nil          # `Point(...p, x: 1)`: the fields not named come from p
  for i in 1 ..< n.kids.len:
    let a = n.kids[i]
    if isSpread(a):
      if i != 1: bad(a, "`...` goes first: later fields override what it copies")
      if st.kind != tyStruct or st.cname.len > 0: bad(a, "`...` copies the fields of a struct written in texel")
      let b = expr(c, a.kids[0], st)
      if not (b.ty == st): mismatch(a.kids[0], "the struct to spread", st, b.ty)
      base = parkName(c, b, a.lo, a.hi)
      continue
    if a.kind != nkNamedArg:
      bad(a, "struct fields are written `name: value`", "e.g. " & st.sname & "(" &
          (if st.fields.len > 0: st.fields[0].name else: "x") & ": ...)")
    var f = -1
    for k, fl in fieldList(st):
      if fl.name == a.text: f = k
    if f < 0: bad(a, st.sname & " has no field `" & a.text & "`")
    if seen[f]: bad(a, "field `" & a.text & "` is given twice")
    seen[f] = true
    let want = fieldList(st)[f].ty
    let v0 = ownedExpr(c, a.kids[0], want)
    let v = coerce(v0, want)
    if v.isNil: mismatch(a.kids[0], "field `" & a.text & "`", want, v0.ty)
    vals.add v
    idx.add f
  for f, fl in fieldList(st):
    if seen[f]: continue
    if st.cname.len > 0: continue          # a C struct: fields left out are zero, as in C
    if base != nil:
      let from0 = ownedExpr(c, newNode(nkField, n.lo, n.hi, fl.name, @[base]), fl.ty)
      vals.add from0
      idx.add f
      continue
    let d = c.defaults[st.sname][f]
    if d.isNil: bad(n, "missing field `" & fl.name & "` of " & st.sname)
    let savedTp = c.tp
    if st.gname.len > 0 and st.gname in c.generics:       # a default may name the type parameters of its own generic type
      var binding = initTable[string, Ty]()
      for i, tn in c.generics[st.gname].tparams: binding[tn] = st.targs[i]
      c.tp = binding
    let v0 = ownedExpr(c, d, fl.ty)
    c.tp = savedTp
    let v = coerce(v0, fl.ty)
    if v.isNil: mismatch(d, "default of field `" & fl.name & "`", fl.ty, v0.ty)
    vals.add v
    idx.add f
  sequenced(c, vals)
  var byField = newSeq[IExpr](fieldList(st).len)
  for k, f in idx: byField[f] = vals[k]
  if st.kind == tyClass:
    return IExpr(kind: ieNew, ty: nullableOf(st, false), args: byField, loc: l, owned: true)
  result = structLit(st, byField, l)
  result.owned = needsRc(st)

proc isVoidArg(a: Node): bool = a.kind == nkName and a.text == "void"

proc variantFinish(c: Ctx, n: Node, et: Ty, vi: int, vals: seq[IExpr]): IExpr =
  var vals = vals
  sequenced(c, vals)
  result = IExpr(kind: ieVariantNew, ty: et, ival: int64(vi), args: vals, loc: locOf(c, n))
  result.owned = needsRc(et)

proc variantValue(c: Ctx, n: Node, et: Ty, vi: int, args: seq[Node]): IExpr =
  ## Build `Enum.Variant(args)`; `args` are the argument nodes (positional or `name: value`).
  let v = et.variants[vi]
  let declared = v.voids.len
  if not (args.len == declared or (v.fields.len == 0 and args.len == 0)):
    bad(n, et.name & "." & v.name & " takes " & $declared & " value(s), found " & $args.len,
        (if v.fields.len > 0: "its fields: " & v.fields.mapIt(it.name & ": " & it.ty.name).join(", ") else: ""))
  var vals: seq[IExpr]
  var stored = 0
  for i, a in args:
    var node = a
    var k = stored
    if a.kind == nkNamedArg:
      k = -1
      for j, f in v.fields:
        if f.name == a.text: k = j
      if k < 0: bad(a, et.name & "." & v.name & " has no field `" & a.text & "`")
      node = a.kids[0]
    elif v.voids[i]:
      if not isVoidArg(a): bad(a, "this field has type void: write `void` (or leave the parentheses empty)")
      continue
    else: inc stored
    let want = v.fields[k].ty
    let v0 = ownedExpr(c, node, want)
    let cv = coerce(v0, want)
    if cv.isNil: mismatch(node, "field `" & v.fields[k].name & "` of " & et.name & "." & v.name, want, v0.ty)
    vals.add cv
  variantFinish(c, n, et, vi, vals)

proc toTypeNode(n: Node): Node =
  ## `Pair[int, str]` written in an expression is an index; as a type it is a generic.
  if n.kind == nkPropagate: return newNode(nkTyNullable, n.lo, n.hi, "", @[toTypeNode(n.kids[0])])   # `Map[str, Node?]`
  if n.kind != nkIndex: return n
  var kids: seq[Node]
  for k in n.kids: kids.add toTypeNode(k)
  newNode(nkTyGeneric, n.lo, n.hi, "", kids)

proc isGenericRef(c: Ctx, n: Node): bool =
  n.kind == nkIndex and n.kids[0].kind == nkName and n.kids[0].text in c.generics

proc unify(c: Ctx, decl: Node, ty: Ty, binding: var Table[string, Ty], tps: seq[string]) =
  ## Match a declared type (`decl`, mentioning type parameters `tps`) against a real type,
  ## recording what each parameter must be.
  case decl.kind
  of nkName:
    if decl.text in tps:
      if decl.text notin binding: binding[decl.text] = ty
  of nkTyGeneric:
    if decl.kids[0].kind != nkName: return
    let base = decl.kids[0].text
    if base == "array":
      if ty.kind == tyArray: unify(c, decl.kids[1], ty.elem, binding, tps)
    elif ty.gname == base:
      for i in 1 ..< decl.kids.len:
        if i - 1 < ty.targs.len: unify(c, decl.kids[i], ty.targs[i - 1], binding, tps)
  of nkTyFn:
    if ty.kind == tyClosure and decl.text != "fnptr":
      for i in 0 ..< decl.kids.high:
        if i < ty.params.len: unify(c, decl.kids[i], ty.params[i], binding, tps)
      if decl.kids[^1].kind != nkEmpty and not ty.ret.isNil: unify(c, decl.kids[^1], ty.ret, binding, tps)
  of nkTyPtr:
    if ty.kind == tyPtr: unify(c, decl.kids[0], ty.elem, binding, tps)
  of nkTyNullable:
    if ty.kind == tyClass: unify(c, decl.kids[0], nullableOf(ty, false), binding, tps)
  else: discard

proc genericVariant(c: Ctx, n: Node, gname: string, vname: string, args: seq[Node], hint: Ty): IExpr =
  ## `ok(v)`, `Opt[int].Some(3)`: construct a variant of a generic enum, taking the type
  ## arguments from the expected type, or else from the values.
  let decl = c.generics[gname]
  var vdecl: Node = nil
  for v in decl.kids:
    if v.text == vname: vdecl = v
  if vdecl.isNil: bad(n, gname & " has no variant `" & vname & "`")
  if hint != nil and hint.kind == tyEnum and hint.gname == gname:
    return variantValue(c, n, hint, variantIndex(hint, vname), args)
  var binding = initTable[string, Ty]()
  let declParams = (if vdecl.kids[0].kind == nkParams: vdecl.kids[0].kids else: @[])
  if args.len != declParams.len and not (args.len == 0):
    bad(n, vname & " takes " & $declParams.len & " value(s), found " & $args.len)
  var pre: seq[IExpr]
  for i, a in args:
    if declParams[i].kids[0].kind == nkName and declParams[i].kids[0].text in decl.tparams and isVoidArg(a):
      binding[declParams[i].kids[0].text] = tVoid
      pre.add nil
      continue
    let v0 = ownedExpr(c, a, nil)
    pre.add v0
    unify(c, declParams[i].kids[0], v0.ty, binding, decl.tparams)
  var targs: seq[Ty]
  for tn in decl.tparams:
    if tn notin binding:
      bad(n, "cannot tell what `" & tn & "` is in " & gname & "[" & decl.tparams.join(", ") & "]",
          "give the expected type, e.g. `let r: " & gname & "[" & decl.tparams.mapIt(if it == tn: "...?" else: "...").join(", ") & "] = ...`")
    targs.add binding[tn]
  let et = instantiateType(c, n, gname, targs)
  let vi = variantIndex(et, vname)
  let v = et.variants[vi]
  var vals: seq[IExpr]
  var stored = 0
  for i in 0 ..< pre.len:
    if v.voids[i]: continue
    let cv = coerce(pre[i], v.fields[stored].ty)
    if cv.isNil: mismatch(args[i], "field of " & et.name & "." & vname, v.fields[stored].ty, pre[i].ty)
    vals.add cv
    inc stored
  variantFinish(c, n, et, vi, vals)

proc findMethod(c: Ctx, t: Ty, name: string): string =
  ## Key of the method `name` of struct or class `t`, looking in its base classes too; "" if none.
  var cur = plainClass(t)
  while not cur.isNil:
    let key = cur.sname & "__" & name
    if key in c.funcs: return key
    cur = cur.super
  if plainClass(t).iface:               # an interface also has the methods of the interfaces it extends
    for p in ifaceClosure(t):
      if p.sname & "__" & name in c.funcs: return p.sname & "__" & name
  ""

proc ufcs(c: Ctx, n: Node, obj: IExpr): IExpr =
  ## `x.f(args)` where x has no method `f` but a function `f` exists: that is `f(x, args)`
  ## (nil when there is no such function). `x` is evaluated once, before the other arguments.
  let callee = n.kids[0]
  if callee.text notin c.funcs and callee.text notin c.genericFns: return nil
  let me = parkName(c, obj, callee.kids[0].lo, callee.kids[0].hi)
  var kids = @[newNode(nkName, callee.lo, callee.hi, callee.text), me]
  for k in n.kids[1 .. ^1]: kids.add k
  expr(c, Node(kind: nkCall, lo: n.lo, hi: n.hi, kids: kids))

proc methodCall(c: Ctx, n: Node): IExpr =
  let callee = n.kids[0]
  let l = locOf(c, n)
  let objNode = callee.kids[0]
  var info: VarInfo
  if objNode.kind == nkName and objNode.text == "super" and not lookup(c, "super", info):
    # super.m(args): the base class's version of m, called without virtual dispatch
    if c.selfTy.isNil or c.selfTy.kind != tyClass or c.selfTy.super.isNil:
      bad(objNode, "`super` is only available in a method of a class that inherits from another")
    let key = findMethod(c, c.selfTy.super, callee.text)
    if key == "": bad(callee, "the base class " & c.selfTy.super.sname & " has no method `" & callee.text & "`")
    let sig = c.funcs[key]
    let me = expr(c, newNode(nkName, objNode.lo, objNode.hi, "self"))
    var args = @[IExpr(kind: ieCast, ty: c.selfTy.super, args: @[me], loc: l)]
    args.add checkArgs(c, n, callee.text, sig.params, 1, 1, sig.refs, sig.ro, sig.defaults)
    sequenced(c, args)
    result = call(key, sig.ret, args, l)
    result.owned = needsRc(sig.ret)
    return
  if objNode.kind == nkName and not lookup(c, objNode.text, info) and objNode.text in c.structs:
    unsupported(callee, "calling `" & objNode.text & "." & callee.text & "` (functions on a type)")
  var obj = expr(c, objNode)
  if obj.ty.kind == tyOwn: obj = deref(obj, l)
  if obj.ty.kind == tyArray:
    case callee.text
    of "push":
      if n.kids.len != 2: bad(n, "`push` takes one value")
      let v0 = ownedExpr(c, n.kids[1], obj.ty.elem)
      let v = coerce(v0, obj.ty.elem)
      if v.isNil: mismatch(n.kids[1], "the value pushed", obj.ty.elem, v0.ty)
      var args = @[stableArg(c, obj), v]
      sequenced(c, args)
      return IExpr(kind: ieBuiltin, builtin: bArrPush, ty: tVoid, args: args, loc: l)
    of "pop":
      if n.kids.len != 1: bad(n, "`pop` takes no arguments")
      result = IExpr(kind: ieBuiltin, builtin: bArrPop, ty: obj.ty.elem, args: @[stableArg(c, obj)],
                     loc: l, owned: true)
      return
    else:
      let u = ufcs(c, n, obj)
      if u != nil: return u
      bad(callee, "an " & obj.ty.name & " has no method `" & callee.text & "`", "arrays have `push`, `pop` and `len`")
  if obj.ty.kind == tyWeak:
    if callee.text != "get": bad(callee, "a " & obj.ty.name & " has no method `" & callee.text & "`", "it has `get()`")
    if n.kids.len != 1: bad(n, "`get` takes no arguments")
    return IExpr(kind: ieBuiltin, builtin: bWeakGet, ty: nullableOf(obj.ty.elem, true), args: @[obj], loc: l, owned: true)
  if obj.ty.isPtr and obj.ty.elem.kind == tyStruct:
    bad(callee, "this is a " & obj.ty.name & "; methods are called on struct values", "use `(*p)." & callee.text & "(...)`")
  if obj.ty.kind == tyClass:
    if obj.ty.nullable:
      obj = IExpr(kind: ieNullCheck, ty: nullableOf(obj.ty, false), args: @[obj], loc: l)
    obj = stableArg(c, obj)
  elif obj.ty.kind != tyStruct:
    let u = ufcs(c, n, obj)
    if u != nil: return u
    bad(callee, "a " & obj.ty.name & " has no methods")
  if obj.ty.kind == tyClass and obj.ty.sname == "Arena" and callee.text == "alloc":
    # arena.alloc(T, n): room for n values of type T, as a T*; lives until the arena goes (std/arena.texel)
    needUnsafe(c, callee, "`alloc` on an Arena")
    if n.kids.len != 3: bad(n, "`alloc` takes a type and a count", "arena.alloc(Point, 3)")
    let t = typeOf(c, n.kids[1])
    if t.kind == tyVoid: bad(n.kids[1], "cannot allocate void")
    let cnt = expr(c, n.kids[2], sizeTy(c.target))
    if not (cnt.ty == sizeTy(c.target)):
      mismatch(n.kids[2], "the count of `alloc`", sizeTy(c.target), cnt.ty)
    var args = @[obj, IExpr(kind: ieSizeof, ty: sizeTy(c.target), tyArg: t, loc: l), cnt]
    sequenced(c, args)
    return castTo(ptrTo(t), call("Arena__take", ptrTo(intTy(8, false)), args, l), l)
  let key = findMethod(c, obj.ty, callee.text)
  if key == "":
    let u = ufcs(c, n, obj)
    if u != nil: return u
    bad(callee, obj.ty.sname & " has no method `" & callee.text & "`")
  let sig = c.funcs[key]
  var args: seq[IExpr]
  if sig.mutSelf:
    if not isLvalue(obj):
      bad(objNode, "`" & callee.text & "` changes its receiver, which must be a variable or a field")
    checkMutable(c, obj, objNode)
    args.add addrOf(obj, l)
  else: args.add obj
  args.add checkArgs(c, n, callee.text, sig.params, 1, 1, sig.refs, sig.ro, sig.defaults, args[0])
  sequenced(c, args)
  result = call(key, sig.ret, args, l)
  if obj.ty.kind == tyClass:
    # a subclass may override it: the backend decides. Through an interface that extends another, the method
    # may belong to the parent, whose dispatcher it is.
    result.vcls = if isIface(obj.ty): key[0 ..< key.len - callee.text.len - 2] else: obj.ty.sname
    result.vname = callee.text
  result.owned = needsRc(sig.ret)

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
        let cv = coerce(e, ft.params[i])         # a pointer to void*, as in C
        if cv.isNil: mismatch(an, "argument " & $(i + 1) & " of `" & callee.text & "`", ft.params[i], e.ty)
        # keep the pointer's own type visible as a cast (the interpreter needs it to lend memory to C)
        e = (if e.ty.kind == tyPtr and ft.params[i].kind == tyPtr: castTo(ft.params[i], e, e.loc) else: cv)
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
  cCall(callee.text, ft.ret, args, l, (if ft.variadic: ft.params.len else: -1))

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
    args.add (if movesOnly(ft.params[i]): own(c, e) else: stableArg(c, e))   # a counted temporary is released after the call
  sequenced(c, args)
  result = IExpr(kind: ieCallPtr, ty: ft.ret, args: args, loc: locOf(c, n))
  result.owned = needsRc(ft.ret)             # a counted result is a new reference, as for any call

proc closureCall(c: Ctx, n: Node, f: IExpr): IExpr =
  let ft = f.ty
  if n.kids.len - 1 != ft.params.len:
    bad(n, "this " & ft.name & " takes " & $ft.params.len & " argument(s), found " & $(n.kids.len - 1))
  var args = @[f]
  for i in 0 ..< ft.params.len:
    let an = n.kids[i + 1]
    let e0 = expr(c, an, ft.params[i])
    let e = coerce(e0, ft.params[i])
    if e.isNil: mismatch(an, "argument " & $(i + 1), ft.params[i], e0.ty)
    args.add stableArg(c, e)
  sequenced(c, args)
  result = IExpr(kind: ieCallClosure, ty: ft.ret, args: args, loc: locOf(c, n))
  result.owned = needsRc(ft.ret)

proc registerFn(c: Ctx, n: Node, key: string, selfTy: Ty)
proc mangleTy(t: Ty): string

proc genericCall(c: Ctx, n: Node, hint: Ty): IExpr =
  ## `first(xs)` where `fn first[T](a: array[T]): T`: work out T from the arguments (and the
  ## expected result), make a copy of the function for those types, and call it.
  let decl = c.genericFns[n.kids[0].text]
  let l = locOf(c, n)
  let params = decl.kids[0].kids
  if n.kids.len - 1 != params.len:
    bad(n, "`" & decl.text & "` takes " & $params.len & " argument(s), found " & $(n.kids.len - 1))
  var binding = initTable[string, Ty]()
  var pre = newSeq[IExpr](params.len)
  var deferred: seq[int]            # function arguments: their types depend on what the others say
  for i, p in params:
    if p.kids[0].kind == nkEmpty: bad(p, "parameter `" & p.text & "` needs a type")
    let a = n.kids[i + 1]
    if a.kind == nkNamedArg: unsupported(a, "named arguments for generic functions")
    let isFnArg = p.kids[0].kind == nkTyFn and p.kids[0].text != "fnptr" and
                  (a.kind == nkLambda or (a.kind == nkName and a.text in c.funcs))
    if isFnArg:
      deferred.add i
      continue
    pre[i] = expr(c, a)
    unify(c, p.kids[0], pre[i].ty, binding, decl.tparams)
  if hint != nil and decl.kids[1].kind != nkEmpty: unify(c, decl.kids[1], hint, binding, decl.tparams)
  proc mentionsUnbound(nd: Node): bool =
    if nd.kind == nkName and nd.text in decl.tparams and nd.text notin binding: return true
    for k in nd.kids:
      if mentionsUnbound(k): return true
  for i in deferred:
    let ft = params[i].kids[0]
    var want = Ty(kind: tyClosure, ret: nil)
    let saved = c.tp
    c.tp = binding
    for k in 0 ..< ft.kids.high:
      if mentionsUnbound(ft.kids[k]):
        c.tp = saved
        bad(n.kids[i + 1], "cannot tell the type of this function's parameters yet",
            "put an argument that fixes `" & decl.tparams.filterIt(it notin binding).join(", ") & "` before it")
      want.params.add typeOf(c, ft.kids[k])
    if ft.kids[^1].kind == nkEmpty: want.ret = tVoid
    elif not mentionsUnbound(ft.kids[^1]): want.ret = typeOf(c, ft.kids[^1])
    c.tp = saved
    pre[i] = expr(c, n.kids[i + 1], want)
    unify(c, ft, pre[i].ty, binding, decl.tparams)
  var targs: seq[Ty]
  var key = decl.text
  for tn in decl.tparams:
    if tn notin binding:
      bad(n, "cannot tell what `" & tn & "` is in " & decl.text, "give the expected type of the result")
    targs.add binding[tn]
    key.add "__" & mangleTy(binding[tn])
  if key notin c.funcs:
    let saved = c.tp
    c.tp = binding
    registerFn(c, decl, key, nil)
    c.tp = saved
  let sig = c.funcs[key]
  var args: seq[IExpr]
  for i, e in pre:
    let cv = coerce(e, sig.params[i].ty)
    if cv.isNil: mismatch(n.kids[i + 1], "argument " & $(i + 1) & " of `" & decl.text & "`", sig.params[i].ty, e.ty)
    args.add stableArg(c, cv)
  sequenced(c, args)
  result = call(key, sig.ret, args, l)
  result.owned = needsRc(sig.ret)

proc callExpr(c: Ctx, n: Node, hint: Ty = nil): IExpr =
  let callee = n.kids[0]
  let l = locOf(c, n)
  if isGenericRef(c, callee):             # Pair[int, str](first: 1, ...)
    let t = typeOf(c, toTypeNode(callee))
    if t.kind == tyStruct: return structLiteral(c, n, t)
    bad(callee, "`" & t.name & "` is not a struct" & (if t.kind == tyClass: "; construct it with `" & t.name & ".new(...)`" else: ""))
  if callee.kind == nkField:
    if isNs(c, callee.kids[0]): return cCall(c, n)
    let tn = callee.kids[0]
    if isGenericRef(c, tn):               # Box[int].new(...), Opt[int].Some(3)
      let t = typeOf(c, toTypeNode(tn))
      if t.kind == tyClass and callee.text == "new": return structLiteral(c, n, t)
      if t.kind == tyEnum:
        let vi = variantIndex(t, callee.text)
        if vi < 0: bad(callee, t.name & " has no variant `" & callee.text & "`")
        return variantValue(c, n, t, vi, n.kids[1 .. ^1])
      bad(callee, t.name & " has no function `" & callee.text & "`")
    if tn.kind == nkName and tn.text in c.generics and c.generics[tn.text].kind == nkEnum and
       not (tn.text in c.scopes[^1]):
      return genericVariant(c, n, tn.text, callee.text, n.kids[1 .. ^1], hint)
    if callee.text == "new" and tn.kind == nkName and tn.text in c.generics and
       hint != nil and hint.gname == tn.text and hint.kind == tyClass:
      return structLiteral(c, n, nullableOf(hint, false))
    if isEnumName(c, tn):
      let et = c.structs[tn.text]
      let vi = variantIndex(et, callee.text)
      if vi < 0: bad(callee, et.name & " has no variant `" & callee.text & "`",
                     "variants: " & et.variants.mapIt(it.name).join(", "))
      return variantValue(c, n, et, vi, n.kids[1 .. ^1])
    if callee.text == "new" and tn.kind == nkName and tn.text in c.structs and
       c.structs[tn.text].kind == tyClass:
      var shadow: VarInfo
      if not lookup(c, tn.text, shadow): return structLiteral(c, n, c.structs[tn.text])
    return methodCall(c, n)
  if callee.kind != nkName: unsupported(callee, "calling this kind of expression")
  if callee.text in c.genericFns:
    var shadow: VarInfo
    if not lookup(c, callee.text, shadow): return genericCall(c, n, hint)
  if callee.text in c.variantAlias and callee.text notin c.funcs:
    var shadow: VarInfo
    if not lookup(c, callee.text, shadow):
      let al = c.variantAlias[callee.text]
      return genericVariant(c, n, al.g, al.v, n.kids[1 .. ^1], hint)
  block localFnPointer:
    var info: VarInfo
    if lookup(c, callee.text, info) and info.ty.kind == tyFn:
      return ptrCall(c, n, varOf(callee.text, info, l))
    if lookup(c, callee.text, info) and info.ty.kind == tyClosure:
      return closureCall(c, n, varOf(callee.text, info, l))
  case callee.text
  of "print": return printCall(c, n)
  of "embed":
    # the text of a file, read when compiling and kept in the program as a string literal (like C23's #embed); the path is
    # relative to the source file that writes the call
    if n.kids.len != 2 or n.kids[1].kind != nkStr: bad(n, "`embed` takes the path of a file as a string literal", "embed(\"data.txt\")")
    let src = c.sm.files[c.sm.fileAt(n.lo)]
    if src.shown.startsWith("std/"): bad(n, "`embed` is not available in the standard library")
    let path = parentDir(src.shown) / n.kids[1].text
    if not fileExists(path): bad(n.kids[1], "cannot read `" & path & "`")
    return strLit(readFile(path), l)
  of "lift":
    # a value as syntax (for macros): an Ast stays itself, str/bool/numbers become literals
    if n.kids.len != 2: bad(n, "`lift` takes one value")
    let v = expr(c, n.kids[1])
    let nm = parkName(c, v, n.kids[1].lo, n.kids[1].hi)
    var f = ""
    if v.ty.kind == tyClass and v.ty.sname == "Ast": return exprRaw(c, nm)
    elif v.ty.kind == tyStr: f = "ast_str"
    elif v.ty.kind == tyBool: f = "ast_bool"
    elif v.ty.isInt: f = "ast_int"
    elif v.ty.kind == tyFloat: f = "ast_float"
    else: bad(n.kids[1], "a " & v.ty.name & " cannot become syntax", "str, bool, numbers and Ast can")
    let arg = (if f == "ast_int": newNode(nkCast, nm.lo, nm.hi, "", @[nm, newNode(nkName, nm.lo, nm.hi, "int64_t")]) else: nm)
    return exprRaw(c, newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, f), arg]))
  of "arg_count":
    if n.kids.len != 1: bad(n, "`arg_count` takes no arguments")
    return IExpr(kind: ieBuiltin, builtin: bArgCount, ty: intTy(32, true), loc: l)
  of "arg":
    if n.kids.len != 2: bad(n, "`arg` takes the number of the argument", "arg(1) is the first argument after the program name")
    let i = expr(c, n.kids[1], intTy(32, true))
    if not (i.ty == intTy(32, true)): mismatch(n.kids[1], "the argument number", intTy(32, true), i.ty)
    return IExpr(kind: ieBuiltin, builtin: bArg, ty: tStr, args: @[i], loc: l)
  of "str_slice":
    if n.kids.len != 4: bad(n, "`str_slice` takes a str and two positions", "str_slice(s, 1, 3) is bytes 1 and 2")
    let s = expr(c, n.kids[1])
    if s.ty.kind != tyStr: bad(n.kids[1], "`str_slice` needs a str, found " & s.ty.name)
    var pos: seq[IExpr]
    for k in 2 .. 3:
      var v = expr(c, n.kids[k], intTy(64, true))
      if v.ty.isInt and not (v.ty == intTy(64, true)):
        let cv = coerce(v, intTy(64, true))
        v = (if cv.isNil: castTo(intTy(64, true), v, v.loc) else: cv)
      if not (v.ty == intTy(64, true)): mismatch(n.kids[k], "a position of `str_slice`", intTy(64, true), v.ty)
      pos.add v
    return IExpr(kind: ieBuiltin, builtin: bStrSlice, ty: tStr, args: @[s, pos[0], pos[1]], loc: l, owned: true)
  of "str_from":
    needUnsafe(c, callee, "`str_from`")
    if n.kids.len != 3: bad(n, "`str_from` takes a pointer and a length", "str_from(bytes, n)")
    let p = expr(c, n.kids[1])
    if not (p.ty.isPtr and p.ty.elem.kind == tyInt and p.ty.elem.bits == 8 and not p.ty.elem.signed):
      bad(n.kids[1], "`str_from` needs a `uint8_t*`, found " & p.ty.name)
    let cnt = expr(c, n.kids[2], sizeTy(c.target))
    let cc = coerce(cnt, sizeTy(c.target))
    if cc.isNil: mismatch(n.kids[2], "the length of `str_from`", sizeTy(c.target), cnt.ty)
    return IExpr(kind: ieBuiltin, builtin: bStrFrom, ty: tStr, args: @[p, cc], loc: l, owned: true)
  of "hash":
    if n.kids.len != 2: bad(n, "`hash` takes one value")
    let h = expr(c, n.kids[1])
    if not (h.ty.isInt or h.ty.kind in {tyBool, tyStr}):
      bad(n.kids[1], "a " & h.ty.name & " cannot be hashed", "integers, bool and str can")
    return IExpr(kind: ieBuiltin, builtin: bHash, ty: intTy(64, false), args: @[h], loc: l)
  of "panic":
    if n.kids.len != 2: bad(n, "`panic` takes one message", "panic(\"what went wrong\")")
    if n.kids[1].kind == nkStr:
      return IExpr(kind: ieBuiltin, builtin: bPanic, ty: tVoid, sval: n.kids[1].text, loc: l)
    let msg = expr(c, n.kids[1])
    if msg.ty.kind != tyStr: bad(n.kids[1], "`panic` needs a str, found " & msg.ty.name)
    return IExpr(kind: ieBuiltin, builtin: bPanic, ty: tVoid, args: @[msg], loc: l)
  of "weak":
    if n.kids.len != 2: bad(n, "`weak` takes one object")
    let o = expr(c, n.kids[1])
    if o.ty.kind != tyClass: bad(n.kids[1], "`weak` needs a class object, found " & o.ty.name)
    let plain = (if o.ty.nullable: o.ty.base else: o.ty)
    return IExpr(kind: ieBuiltin, builtin: bWeakNew, ty: Ty(kind: tyWeak, elem: plain), args: @[o], loc: l, owned: true)
  of "c_str":
    needUnsafe(c, callee, "`c_str`")
    if n.kids.len != 2: bad(n, "`c_str` takes one str")
    let s = expr(c, n.kids[1])
    if s.ty.kind != tyStr: bad(n.kids[1], "`c_str` needs a str, found " & s.ty.name)
    return IExpr(kind: ieBuiltin, builtin: bStrCStr, ty: ptrTo(cTypeNamed(c.target, "char")), args: @[s], loc: l)
  of "sizeof":
    if n.kids.len != 2: bad(n, "`sizeof` takes one type")
    let t = typeOf(c, n.kids[1])
    if t.kind == tyVoid: bad(n.kids[1], "void has no size")
    return sizeOfTy(t, sizeTy(c.target), l)
  of "box":
    if n.kids.len != 2: bad(n, "`box` takes one value", "box(Point(x: 1.0, y: 2.0))")
    let hintEl = if hint != nil and hint.kind == tyOwn: hint.elem else: nil
    let v = ownedExpr(c, n.kids[1], hintEl)
    if v.ty.kind notin {tyStruct, tyEnum} or v.ty.cname.len > 0 or v.ty.opaque:
      bad(n.kids[1], "`box` needs a struct or enum value, found " & v.ty.name,
          (if v.ty.kind == tyClass: "a class is already a shared heap object" else: ""))
    return IExpr(kind: ieBox, ty: Ty(kind: tyOwn, elem: v.ty), args: @[v], loc: l, owned: true)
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
    if c.structs[callee.text].kind == tyClass:
      bad(callee, callee.text & " is a class: construct it with `" & callee.text & ".new(...)`")
    return structLiteral(c, n, c.structs[callee.text])
  if callee.text notin c.funcs:
    bad(callee, "unknown function `" & callee.text & "`")
  let sig = c.funcs[callee.text]
  var args = checkArgs(c, n, callee.text, sig.params, 0, 1, sig.refs, sig.ro, sig.defaults)
  sequenced(c, args)
  result = call(callee.text, sig.ret, args, l)
  result.owned = needsRc(sig.ret)

proc constLiteral(e: IExpr): bool =
  ## Is `e` made only of literals (numbers, bools, strings, arrays of those)?
  case e.kind
  of ieInt, ieFloat, ieBool, ieStr: true
  of ieRetain: constLiteral(e.args[0])
  of ieArrayLit:
    for a in e.args:
      if not constLiteral(a): return false
    true
  else: false

proc constExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  ## A top-level `const` is its value written out at the use, so it has no storage and no order.
  let d = c.consts[n.text]
  if c.constDepth > 16: bad(n, "constants refer to each other in a circle")
  var ann: Ty = nil
  if d.kids[1].kind != nkEmpty: ann = typeOf(c, d.kids[1])
  inc c.constDepth
  var v = exprRaw(c, d.kids[2], (if ann != nil: ann else: hint))
  dec c.constDepth
  if ann != nil:
    let cv = coerce(v, ann)
    if cv.isNil: mismatch(d.kids[2], "value of constant `" & n.text & "`", ann, v.ty)
    v = cv
  if v.ty.kind == tyArray and constLiteral(v): return v        # a fresh array at every use
  if v.ty.kind notin {tyInt, tyFloat, tyBool, tyStr} or v.owned:
    bad(d.kids[2], "a top-level constant must be a number, bool, string or array of those", "its value is copied into every use")
  v

proc mapLiteral(c: Ctx, n: Node, hint: Ty): IExpr =
  let l = locOf(c, n)
  var kt, vt: Ty
  if hint != nil and isMap(hint):
    kt = hint.targs[0]
    vt = hint.targs[1]
  elif n.kids.len > 0:
    # the types come from the first pair, lowered into a buffer that is thrown away
    let saved = c.outp
    let nf = c.frames[^1].len
    c.outp = @[]
    let k0 = expr(c, n.kids[0].kids[0])
    let v0 = expr(c, n.kids[0].kids[1])
    c.outp = saved
    c.frames[^1].setLen(nf)
    kt = k0.ty
    vt = v0.ty
  else:
    bad(n, "an empty map needs a type", "write `let m: Map[str, int] = {}`")
  let savedTp = c.tp
  c.tp["map_k__"] = kt
  c.tp["map_v__"] = vt
  let mk = newNode(nkIndex, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, "Map"),
                   newNode(nkName, n.lo, n.hi, "map_k__"), newNode(nkName, n.lo, n.hi, "map_v__")])
  let made = exprRaw(c, newNode(nkCall, n.lo, n.hi, "", @[newNode(nkField, n.lo, n.hi, "new", @[mk])]))
  c.tp = savedTp
  let nm = parkName(c, made, n.lo, n.hi)
  for pair in n.kids:
    stmt(c, methodNode(nm, "set", @[pair.kids[0], pair.kids[1]], pair))
  var info: VarInfo
  discard lookup(c, nm.text, info)
  own(c, varOf(nm.text, info, l))

proc exprRaw(c: Ctx, n: Node, hint: Ty = nil): IExpr =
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
  of nkInterp:
    var calls: seq[IExpr]
    var vals: seq[IExpr]
    for part in n.kids:
      if part.kind != nkStr: vals.add expr(c, part.kids[0])
    sequenced(c, vals, ordered = true)
    var next = 0
    for part in n.kids:
      if part.kind == nkStr:
        if part.text.len > 0: calls.add writeCall(c, strLit(part.text, l), "", part)
      else:
        calls.add writeCall(c, vals[next], part.text, part)
        inc next
    IExpr(kind: ieInterp, ty: tStr, args: calls, loc: l, owned: true)
  of nkName:
    var info: VarInfo
    if lookup(c, n.text, info):
      if info.moved: bad(n, "`" & n.text & "` was moved earlier and has no value now", "assign it a new value first")
      if info.captured and movesOnly(info.ty):
        bad(n, "an `own` value cannot be captured by a closure",
            "a closure copies what it captures and an `own` value has one owner; pass what it needs another way")
      varOf(n.text, info, l)
    elif n.text in c.variantAlias and n.text notin c.funcs:
      let al = c.variantAlias[n.text]
      genericVariant(c, n, al.g, al.v, @[], hint)
    elif n.text in c.consts: constExpr(c, n, hint)
    elif n.text in c.funcs and hint != nil and hint.kind == tyClosure:
      fnRefClosure(c, n, n.text, hint)
    elif n.text in c.funcs:
      let sig = c.funcs[n.text]
      if sig.isMethod: bad(n, "`" & n.text & "` is a method; call it as `value." & n.text & "(...)`")
      var ft = Ty(kind: tyFn, ret: sig.ret)
      for p in sig.params: ft.params.add p.ty
      IExpr(kind: ieFnRef, ty: ft, sval: n.text, loc: l)
    else: bad(n, "unknown name `" & n.text & "`")
  of nkArray:
    if n.kids.anyIt(isSpread(it)): return spreadArray(c, n, hint)
    var want: Ty = nil
    if hint != nil and hint.kind == tyArray: want = hint.elem
    var vals: seq[IExpr]
    for i, k in n.kids:
      let v0 = ownedExpr(c, k, want)
      if want.isNil: want = v0.ty
      if v0.ty.kind == tyVoid: bad(k, "this expression has no value")
      let v = coerce(v0, want)
      if v.isNil: mismatch(k, "array element " & $(i + 1), want, v0.ty)
      vals.add v
    if want.isNil:
      bad(n, "an empty array needs a type", "write `let a: array[int] = []`")
    sequenced(c, vals)
    IExpr(kind: ieArrayLit, ty: Ty(kind: tyArray, elem: want), args: vals, loc: l, owned: true)
  of nkMap: mapLiteral(c, n, hint)
  of nkTuple:
    if n.kids.len == 0: voidExpr()
    else:
      # (a, b): the generic struct `Tuple2[A, B]` of the prelude, with the members' types
      let l = locOf(c, n)
      if n.kids.len > 6: unsupported(n, "tuples of more than six members")
      let want = (if hint != nil and hint.gname == "Tuple" & $n.kids.len: hint.targs else: @[])
      var vals: seq[IExpr]
      for i, k in n.kids:
        let v0 = ownedExpr(c, k, (if want.len > 0: want[i] else: nil))
        if v0.ty.kind == tyVoid: bad(k, "this expression has no value")
        var v = v0
        if want.len > 0:
          v = coerce(v0, want[i])
          if v.isNil: mismatch(k, "tuple member " & $(i + 1), want[i], v0.ty)
        vals.add v
      sequenced(c, vals)
      let st = instantiateType(c, n, "Tuple" & $n.kids.len, vals.mapIt(it.ty))
      let tup = structLit(st, vals, l)
      tup.owned = needsRc(st)
      tup
  of nkUnary: unaryExpr(c, n, hint)
  of nkBinary: binaryExpr(c, n, hint)
  of nkCast: castExpr(c, n)
  of nkIs: isExpr(c, n)
  of nkTernary, nkIf:
    if n.kind == nkIf: ifExpr(c, n, hint)
    else:
      let cnd = cond(c, n.kids[0])
      let m0 = moveSnap(c)
      let (tS, tV, tI) = valueOf(c, n.kids[1], hint)
      let m1 = moveSnap(c)
      setMoves(c, m0)
      let (eS, eV, eI) = valueOf(c, n.kids[2], hint)
      setMoves(c, m1 & moveSnap(c))
      finishSelect(c, n, cnd, tS, tV, tI, eS, eV, eI)
  of nkCall:
    for k in n.kids[1 .. ^1]:
      if isSpread(k) and not (n.kids[0].kind == nkName and n.kids[0].text in c.structs):
        bad(k, "a call cannot take a spread", "arrays have no fixed length, so they cannot become a fixed list of arguments; `...` works in array and struct literals")
    callExpr(c, n, hint)
  of nkBlock: blockValue(c, n, hint)
  of nkNull:
    if hint != nil and hint.kind == tyClass and not hint.nullable:
      bad(n, "a " & hint.name & " is never NULL", "declare it `" & hint.name & "?` if it can be NULL")
    if hint == nil or hint.kind notin {tyPtr, tyFn, tyWeak} and not (hint.kind == tyClass and hint.nullable):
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
  of nkMatch: matchExpr(c, n, hint)
  of nkLambda: lambdaExpr(c, n, hint)
  of nkPropagate: propagateExpr(c, n)
  else: unsupported(n, "`" & kindName(n.kind) & "`")

# --------------------------------------------------------------- statements

type
  ArmShape = tuple[kind: int, bindings: seq[Node], lit: Node]
  MatchCtx = ref object
    n: Node
    hint: Ty
    sc: IExpr
    st: Ty
    shapes: seq[ArmShape]
    arms: seq[Node]
    catchAll: bool
    loc: Loc

proc matchBuild(c: Ctx, m: MatchCtx, i: int): IExpr

proc matchArm(c: Ctx, m: MatchCtx, i: int): IExpr =
  ## Bindings, then the arm's body; the value is settled before the arm's locals are released.
  let arm = m.arms[i]
  let l = m.loc
  pushScope(c)
  let sh = m.shapes[i]
  if sh.kind >= 0:
    var k = 0
    for a in sh.bindings:
      let f = m.st.variants[sh.kind].fields[k]
      inc k
      if a.text == "_": continue
      reserved(a, a.text)
      declare(c, a, a.text, f.ty, false)
      let fe = IExpr(kind: ieVarField, ty: f.ty, ival: int64(sh.kind), sval: f.name, args: @[m.sc], loc: l)
      emit(c, stmt(isVar, l, name = a.text, ty = f.ty, a = own(c, fe)))
      track(c, a.text, f.ty)
  let body = arm.kids[2]
  result = (if body.kind == nkBlock: blockValue(c, body, m.hint) else: exprRaw(c, body, m.hint))
  if c.frames[^1].len > 0 and result.ty.kind != tyVoid: result = settle(c, result)
  popScope(c)

proc matchBuild(c: Ctx, m: MatchCtx, i: int): IExpr =
  let sh = m.shapes[i]
  let l = m.loc
  var test: IExpr = nil
  if sh.kind >= 0 and not (i == m.shapes.high and not m.catchAll and m.st.kind == tyEnum):
    test = binary(opEq, tBool, IExpr(kind: ieTagOf, ty: intTy(32, true), args: @[m.sc], loc: l),
                  intLit(intTy(32, true), int64(sh.kind), l), l)
  elif sh.kind == -1:
    let pv = expr(c, sh.lit, m.st)
    test = binPair(c, sh.lit, "==", m.sc, pv)
  if test.isNil: return matchArm(c, m, i)
  var tV, eV: IExpr
  var tI, eI: Frame
  let m0 = moveSnap(c)
  let tS = captureOpen(c, tI):
    tV = matchArm(c, m, i)
  let m1 = moveSnap(c)
  setMoves(c, m0)
  let eS = captureOpen(c, eI):
    eV = matchBuild(c, m, i + 1)
  setMoves(c, m1 & moveSnap(c))
  result = finishSelect(c, m.n, test, tS, tV, tI, eS, eV, eI)

proc matchExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let l = locOf(c, n)
  let arms = n.kids[1 .. ^1]
  var sc = exprRaw(c, n.kids[0])
  if sc.ty.kind == tyVoid: bad(n.kids[0], "this expression has no value to match on")
  if sc.kind != ieVar or isGlobalVar(c, sc.sval):   # look at the value once, in a variable of our own (a global can be assigned by anything the arms call)
    let t = newTmpName(c)
    emit(c, stmt(isVar, l, name = t, ty = sc.ty, a = own(c, sc)))
    track(c, t, sc.ty)
    sc = varRef(t, sc.ty, l)
  let st = sc.ty
  # what each arm tests: -2 = matches everything, -1 = a literal/value, >= 0 = that variant
  var shapes: seq[ArmShape]
  var covered = newSeq[bool](st.variants.len)
  var catchAll = false
  for arm in arms:
    if arm.kids[1].kind != nkEmpty: unsupported(arm.kids[1], "guards in `match` arms")
    let pat = arm.kids[0]
    var sh: ArmShape = (-1, @[], pat)
    if pat.kind == nkName and pat.text == "_":
      sh.kind = -2
    elif st.kind == tyEnum:
      var vname = ""
      var args: seq[Node]
      case pat.kind
      of nkName: vname = pat.text
      of nkField:
        if isEnumName(c, pat.kids[0]) and pat.kids[0].text == st.sname: vname = pat.text
        else: bad(pat, "this pattern is not a variant of " & st.name)
      of nkCall:
        let cal = pat.kids[0]
        if cal.kind == nkName: vname = cal.text
        elif cal.kind == nkField and isEnumName(c, cal.kids[0]) and cal.kids[0].text == st.sname: vname = cal.text
        else: bad(pat, "this pattern is not a variant of " & st.name)
        args = pat.kids[1 .. ^1]
      else: bad(pat, "this pattern is not a variant of " & st.name, "write `Variant`, `Variant(a, b)` or `_`")
      let vi = variantIndex(st, vname)
      if vi < 0: bad(pat, st.name & " has no variant `" & vname & "`",
                     "variants: " & st.variants.mapIt(it.name).join(", ") & "; use `_` to match anything")
      let nf = st.variants[vi].fields.len
      if not (args.len == nf or (nf == 0 and args.len == 1 and args[0].kind == nkName and args[0].text == "_")):
        bad(pat, st.name & "." & vname & " has " & $nf & " value(s), the pattern names " & $args.len)
      for a in args:
        if a.kind != nkName: unsupported(a, "this kind of sub-pattern (use a name or `_`)")
      if covered[vi]: bad(pat, "variant `" & vname & "` is already matched by an earlier arm")
      covered[vi] = true
      sh.kind = vi
      sh.bindings = (if nf == 0: @[] else: args)
    else:
      if pat.kind == nkName and pat.text != "true" and pat.text != "false" and litKind(pat) == lkNone:
        bad(pat, "only `_` and literal values can be matched in a " & st.name,
            "to name the value, write `_` and use the matched expression")
    if sh.kind == -2: catchAll = true
    shapes.add sh
  if not catchAll:
    if st.kind == tyEnum:
      var missing: seq[string]
      for i, cv in covered:
        if not cv: missing.add st.variants[i].name
      if missing.len > 0:
        bad(n, "this `match` does not cover " & missing.join(", "), "add the missing arms, or `| _ => ...`")
    elif st.kind == tyBool:
      var t, f = false
      for sh in shapes:
        if sh.lit.kind == nkBool: (if sh.lit.text == "true": t = true else: f = true)
      if not (t and f): bad(n, "this `match` on a bool must cover both true and false, or end with `| _ => ...`")
    else:
      bad(n, "this `match` on " & (if st.kind == tyStr: "a str" else: "a " & st.name) & " needs a final `| _ => ...` arm")

  var mc = MatchCtx(n: n, hint: hint, sc: sc, st: st, shapes: shapes, arms: arms, catchAll: catchAll, loc: l)
  matchBuild(c, mc, 0)

proc propagateExpr(c: Ctx, n: Node): IExpr =
  ## `r?`: on an err, return it from this function; otherwise the ok value.
  let l = locOf(c, n)
  var r = exprRaw(c, n.kids[0])
  if r.ty.kind != tyEnum or r.ty.gname != "Result":
    bad(n, "`?` needs a Result, found " & r.ty.name, "it returns early with the err")
  if c.retTy.kind != tyEnum or c.retTy.gname != "Result":
    bad(n, "`?` can only be used in a function that returns a Result", "this function returns " & c.retTy.name)
  if r.kind != ieVar:
    let t = newTmpName(c)
    emit(c, stmt(isVar, l, name = t, ty = r.ty, a = own(c, r)))
    track(c, t, r.ty)
    r = varRef(t, r.ty, l)
  let errI = variantIndex(r.ty, "err")
  let okI = variantIndex(r.ty, "ok")
  let rErrI = variantIndex(c.retTy, "err")
  let ef = r.ty.variants[errI].fields[0]
  let rf = c.retTy.variants[rErrI].fields[0]
  if not (ef.ty == rf.ty):
    bad(n, "the error type " & ef.ty.name & " does not fit this function's " & rf.ty.name)
  let thenS = capture(c):
    let payload = own(c, IExpr(kind: ieVarField, ty: ef.ty, ival: int64(errI), sval: ef.name, args: @[r], loc: l))
    let rv = IExpr(kind: ieVariantNew, ty: c.retTy, ival: int64(rErrI), args: @[payload], loc: l,
                   owned: needsRc(c.retTy))
    emitReturn(c, l, rv)
  emit(c, stmt(isIf, l, a = binary(opEq, tBool, IExpr(kind: ieTagOf, ty: intTy(32, true), args: @[r], loc: l),
                                   intLit(intTy(32, true), int64(errI), l), l), body = thenS))
  if r.ty.variants[okI].fields.len == 0: return voidExpr()
  let f = r.ty.variants[okI].fields[0]
  let t = newTmpName(c)
  emit(c, stmt(isVar, l, name = t, ty = f.ty,
               a = own(c, IExpr(kind: ieVarField, ty: f.ty, ival: int64(okI), sval: f.name, args: @[r], loc: l))))
  track(c, t, f.ty)
  varRef(t, f.ty, l)

proc closureHandle(): Ty = Ty(kind: tyClosure, ret: tVoid)

proc addClosure(c: Ctx, lamName: string, caps: seq[Field], params: seq[Param], ret: Ty,
                body: seq[IStmt], loc: Loc): int =
  ## Register a lambda function and its environment layout; returns the closure id.
  c.closures.add IClosure(lambda: lamName, captures: caps, params: params, ret: ret)
  result = c.closures.len
  var ps = @[("tx_env", closureHandle())]
  ps.add params
  c.lambdas.add IFunc(name: lamName, env: result, params: ps, ret: ret, body: body, loc: loc)

proc fnRefClosure(c: Ctx, n: Node, name: string, want: Ty): IExpr =
  ## A named function used where a closure is expected: a closure with nothing captured.
  let l = locOf(c, n)
  let sig = c.funcs[name]
  if sig.isMethod: bad(n, "`" & name & "` is a method; call it as `value." & name & "(...)`")
  if sig.params.len != want.params.len:
    bad(n, "`" & name & "` takes " & $sig.params.len & " argument(s), a " & want.name & " takes " & $want.params.len)
  for i, p in sig.params:
    if not (p.ty == want.params[i]): mismatch(n, "parameter " & $(i + 1) & " of `" & name & "`", want.params[i], p.ty)
  if not want.ret.isNil and not (sig.ret == want.ret): mismatch(n, "the result of `" & name & "`", want.ret, sig.ret)
  inc c.lamN
  var args: seq[IExpr]
  for p in sig.params: args.add varRef(p.name, p.ty, l)
  let callE = call(name, sig.ret, args, l)
  let body = (if sig.ret.kind == tyVoid: @[stmt(isExpr, l, a = callE)] else: @[stmt(isReturn, l, a = callE)])
  let id = addClosure(c, "tx_lam" & $c.lamN, @[], sig.params, sig.ret, body, l)
  var cl = Ty(kind: tyClosure, ret: sig.ret)
  for p in sig.params: cl.params.add p.ty
  IExpr(kind: ieClosure, ty: cl, ival: int64(id), args: @[], loc: l, owned: true)

proc lambdaExpr(c: Ctx, n: Node, hint: Ty): IExpr =
  let l = locOf(c, n)
  let params = n.kids[0].kids
  for p in params:
    if nfVar in p.flags or nfRef in p.flags:
      unsupported(p, "`" & (if nfVar in p.flags: "var" else: "ref") & "` parameters in a closure")
  var want: Ty = nil
  # where a C function pointer is expected, a lambda that uses nothing from outside is one
  let asPtr = hint != nil and hint.kind == tyFn
  if hint != nil and hint.kind in {tyClosure, tyFn}: want = hint
  if want != nil and want.params.len != params.len:
    bad(n, "this function takes " & $params.len & " parameter(s), but " & want.name & " is expected")
  var ptypes: seq[Param]
  for i, p in params:
    var t: Ty
    if p.kids[0].kind != nkEmpty: t = typeOf(c, p.kids[0])
    elif want != nil: t = want.params[i]
    else: bad(p, "the type of parameter `" & p.text & "` is unknown here",
              "write it (`fn(" & p.text & ": int) ...`) or pass the function where its type is known")
    if want != nil and not (t == want.params[i]): mismatch(p, "parameter `" & p.text & "`", want.params[i], t)
    ptypes.add (p.text, t)
  # lower the body as a function of its own
  let saved = (c.outp, c.frames, c.loopFrames, c.retTy, c.loops, c.tmpN, c.unsafeDepth)
  let cx = CaptureCtx(base: c.scopes.len)
  c.captures.add cx
  c.outp = @[]
  c.frames = @[]
  c.loopFrames = @[]
  c.loops = 0
  c.tmpN = 0
  c.unsafeDepth = 0
  var ret: Ty = (if want != nil: want.ret else: nil)
  c.retTy = (if ret.isNil: tVoid else: ret)
  pushScope(c)
  cx.frame = 0
  for (pn, pt) in ptypes:
    reserved(n, pn)
    if pn in c.scopes[^1]: bad(n, "parameter `" & pn & "` is declared twice")
    c.scopes[^1][pn] = VarInfo(ty: pt, mut: false)
  let body = n.kids[1]
  var stmts: seq[IStmt]
  let wantRet = ret
  stmts = capture(c):
    let v = (if body.kind == nkBlock: blockValue(c, body, wantRet) else: exprRaw(c, body, wantRet))
    if v.ty.kind == tyVoid or (not wantRet.isNil and wantRet.kind == tyVoid):
      keepEffect(c, v)           # a void call is a value too: it must still run
      if ret.isNil: ret = tVoid
    else:
      let cv = (if wantRet.isNil: v else: coerce(v, wantRet))
      if cv.isNil: mismatch(body, "the value of this function", wantRet, v.ty)
      if ret.isNil: ret = v.ty
      emitReturn(c, v.loc, cv)
  if ret.kind == tyVoid: stmts.add releaseStmts(c.frames[0], l)
  let caps = cx.caps
  let entry = cx.entry
  c.scopes.setLen(cx.base)
  discard c.captures.pop()
  (c.outp, c.frames, c.loopFrames, c.retTy, c.loops, c.tmpN, c.unsafeDepth) = saved
  inc c.lamN
  if asPtr:
    if caps.len > 0:
      bad(n, "this function uses `" & caps[0].name & "` from outside, so it cannot be a C function pointer",
          "a fnptr has nowhere to keep data: write a `fn(...)` closure, or pass the data through the C library's user-data argument")
    let fname = "tx_lam" & $c.lamN
    c.lambdas.add IFunc(name: fname, params: ptypes, ret: ret, body: stmts, loc: l)
    return IExpr(kind: ieFnRef, ty: hint, sval: fname, loc: l)
  let id = addClosure(c, "tx_lam" & $c.lamN, caps, ptypes, ret, entry & stmts, l)
  for e in cx.envRefs: e.ival = int64(id)
  var cl = Ty(kind: tyClosure, ret: ret)
  for p in ptypes: cl.params.add p.ty
  var vals: seq[IExpr]
  for f in caps:
    var info: VarInfo
    discard lookup(c, f.name, info)
    vals.add own(c, varOf(f.name, info, l))
  IExpr(kind: ieClosure, ty: cl, ival: int64(id), args: vals, loc: l, owned: true)

proc expr(c: Ctx, n: Node, hint: Ty = nil): IExpr =
  ## The value of `n` for reading: an owned temporary is parked in a variable so that it is
  ## released at the end of the scope. Use `ownedExpr` where the value is taken over.
  result = hoistOwned(c, exprRaw(c, n, hint))
  result.at = c.outp.len + 1

proc ownedExpr(c: Ctx, n: Node, hint: Ty = nil): IExpr =
  result = own(c, exprRaw(c, n, hint))
  result.at = c.outp.len + 1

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
    else: result = exprRaw(c, s, hint)
  # the value may read locals this block is about to release: evaluate it first
  if c.frames[^1].len > 0:
    if result.ty.kind != tyVoid: result = settle(c, result)
    else:
      keepEffect(c, result)             # a call with temporaries must run before they are released
      result = voidExpr()
  popScope(c)

proc ifStmt(c: Ctx, n: Node) =
  let cnd = cond(c, n.kids[0])
  let m0 = moveSnap(c)
  let body = blockStmts(c, n.kids[1])
  let m1 = moveSnap(c)
  setMoves(c, m0)
  var els: seq[IStmt]
  let e = n.kids[2]
  if e.kind == nkIf:
    els = capture(c):
      ifStmt(c, e)
  elif e.kind != nkEmpty: els = blockStmts(c, e)
  setMoves(c, m1 & moveSnap(c))        # moved if either arm moved it
  emit(c, stmt(isIf, cnd.loc, a = cnd, body = body, els = els))

proc loopBody(c: Ctx, n: Node, loopVar = "", ty: Ty = nil): seq[IStmt] =
  inc c.loops
  c.loopFrames.add c.frames.len
  result = capture(c):
    pushScope(c)
    if loopVar.len > 0: c.scopes[^1][loopVar] = VarInfo(ty: ty, mut: false)
    for s in n.kids: stmt(c, s)
    popScope(c)
  discard c.loopFrames.pop()
  dec c.loops

proc mapFor(c: Ctx, n: Node, m: IExpr) =
  ## `for k, v in m` (or `for k in m`) walks the entries in insertion order; it is a loop over
  ## the key array that skips removed entries.
  let pat = n.kids[0]
  var kName, vName: Node
  if pat.kind == nkName: kName = pat
  elif pat.kind == nkTuple and pat.kids.len == 2 and pat.kids[0].kind == nkName and pat.kids[1].kind == nkName:
    kName = pat.kids[0]
    vName = pat.kids[1]
  else: unsupported(pat, "this loop pattern over a map (`k` or `k, v`)")
  pushScope(c)
  let it = n.kids[1]
  let nm = parkName(c, m, it.lo, it.hi)
  let idx = newNode(nkName, it.lo, it.hi, "i__map")
  let fld = proc (f: string): Node = newNode(nkField, it.lo, it.hi, f, @[nm])
  var body: seq[Node]
  if vName != nil:
    body.add newNode(nkLet, vName.lo, vName.hi, "", @[vName, newNode(nkEmpty, vName.lo, vName.lo),
                     newNode(nkIndex, vName.lo, vName.hi, "", @[fld("vals"), idx])])
  body.add n.kids[2].kids
  let live = newNode(nkIf, n.lo, n.hi, "", @[newNode(nkIndex, it.lo, it.hi, "", @[fld("alive"), idx]),
                     newNode(nkBlock, n.kids[2].lo, n.kids[2].hi, "", body), newNode(nkEmpty, n.hi, n.hi)])
  # adding or removing a key while the loop walks the map would shift what the loop indexes: abort instead
  inc c.tmpN
  let verName = newNode(nkName, it.lo, it.hi, "ver__map" & $c.tmpN)
  stmt(c, newNode(nkLet, it.lo, it.hi, "", @[verName, newNode(nkEmpty, it.lo, it.lo), fld("changes")]))
  let msg = newNode(nkStr, it.lo, it.hi, "a map was changed (key added or removed) while this loop was walking it; collect the keys first and change the map after the loop")
  let check = newNode(nkIf, it.lo, it.hi, "", @[newNode(nkBinary, it.lo, it.hi, "!=", @[fld("changes"), verName]),
                      newNode(nkBlock, it.lo, it.hi, "", @[newNode(nkCall, it.lo, it.hi, "", @[newNode(nkName, it.lo, it.hi, "panic"), msg])]),
                      newNode(nkEmpty, it.hi, it.hi)])
  let loop = newNode(nkFor, n.lo, n.hi, "", @[newNode(nkTuple, pat.lo, pat.hi, "", @[idx, kName]), fld("keys"),
                     newNode(nkBlock, n.kids[2].lo, n.kids[2].hi, "", @[check, live])])
  stmt(c, loop)
  popScope(c)

proc stmt(c: Ctx, n: Node) =
  let l = locOf(c, n)
  case n.kind
  of nkDefer:
    # runs when the enclosing scope ends, on every way out (end, return, break, continue)
    let code = capture(c):
      stmt(c, n.kids[0])
    c.frames[^1].add ("", nil, code)
  of nkLet, nkVar, nkConst:
    if n.kids[0].kind == nkTuple:
      # `let (a, b) = pair`: the pair is held in a hidden variable and each name takes a member of it
      if n.kind == nkConst: bad(n, "a constant cannot be taken apart; write `const` for one name")
      if n.kids[2].kind == nkEmpty: bad(n, "a tuple pattern needs a value: `let (a, b) = ...`")
      let pat = n.kids[0]
      var ann: Ty = nil
      if n.kids[1].kind != nkEmpty: ann = typeOf(c, n.kids[1])
      let v = ownedExpr(c, n.kids[2], ann)
      if v.ty.gname != "Tuple" & $pat.kids.len:
        bad(n.kids[2], "this is " & (if v.ty.gname.startsWith("Tuple"): "a tuple of " & v.ty.gname[5 .. ^1] else: "a " & v.ty.name) &
            ", not a tuple of " & $pat.kids.len, "write one name for each member")
      let t = newTmpName(c)
      emit(c, stmt(isVar, v.loc, name = t, ty = v.ty, a = own(c, v)))
      track(c, t, v.ty)
      c.scopes[^1][t] = VarInfo(ty: v.ty, mut: false)
      for i, nm in pat.kids:
        if nm.text == "_": continue
        let src = newNode(nkField, nm.lo, nm.hi, "_" & $i, @[newNode(nkName, nm.lo, nm.hi, t)])
        stmt(c, newNode(n.kind, nm.lo, nm.hi, "", @[nm, empty(nm.hi), src]))
      return
    let nameNode = n.kids[0]
    var ann: Ty = nil
    if n.kids[1].kind != nkEmpty: ann = typeOf(c, n.kids[1])
    if n.kids[2].kind == nkEmpty:
      bad(n, "`" & nameNode.text & "` needs an initial value for now")
    var v = ownedExpr(c, n.kids[2], ann)
    if v.ty.kind == tyVoid: bad(n.kids[2], "this expression has no value")
    if ann != nil:
      let cv = coerce(v, ann)
      if cv.isNil: mismatch(n.kids[2], "initializer of `" & nameNode.text & "`", ann, v.ty)
      v = cv
    declare(c, nameNode, nameNode.text, v.ty, n.kind == nkVar)
    emit(c, stmt(isVar, l, name = nameNode.text, ty = v.ty, a = v))
    track(c, nameNode.text, v.ty)
  of nkAssign:
    let t = n.kids[0]
    var lhs: IExpr
    case t.kind
    of nkName:
      var info: VarInfo
      if not lookup(c, t.text, info): bad(t, "unknown name `" & t.text & "`")
      lhs = varOf(t.text, info, locOf(c, t))
    of nkField, nkArrow: lhs = fieldExpr(c, t)
    of nkIndex:
      let b = expr(c, t.kids[0])
      if isMap(b.ty):                   # m[k] = v is m.set(k, v); m[k] += v is m.set(k, m.at(k) + v)
        let key = expr(c, t.kids[1], b.ty.targs[0])
        let nm = parkName(c, b, t.kids[0].lo, t.kids[0].hi)
        let kn = parkName(c, key, t.kids[1].lo, t.kids[1].hi)
        var val = n.kids[1]
        if n.text != "=":
          val = newNode(nkBinary, n.lo, n.hi, n.text[0 .. ^2], @[methodNode(nm, "at", @[kn], t), n.kids[1]])
        stmt(c, methodNode(nm, "set", @[kn, val], n))
        return
      lhs = indexExpr(c, t, b)
    of nkUnary:
      if t.text != "*": bad(t, "cannot assign to this expression")
      lhs = expr(c, t)
    else: bad(t, "cannot assign to this expression")
    if not isLvalue(lhs): bad(t, "cannot assign to this expression")
    checkMutable(c, lhs, t)
    let what = if t.kind == nkName: "assignment to `" & t.text & "`" else: "assignment"
    var v: IExpr
    if n.text == "=":
      let v0 = ownedExpr(c, n.kids[1], lhs.ty)
      v = coerce(v0, lhs.ty)
      if v.isNil: mismatch(n.kids[1], what, lhs.ty, v0.ty)
      if t.kind == nkName and movesOnly(lhs.ty):         # a moved-from variable holds a value again
        for i in countdown(c.scopes.high, 0):
          if t.text in c.scopes[i]:
            c.scopes[i][t.text].moved = false
            break
      if needsRc(lhs.ty):
        # take the new value first, store it, then release what the place held before
        if not isPure(lhs):     # evaluate the target's address once
          let pt = newTmp(c)
          emit(c, stmt(isVar, l, name = pt, ty = ptrTo(lhs.ty), a = addrOf(lhs, l)))
          lhs = deref(varRef(pt, ptrTo(lhs.ty), l), l)
        let tn = newTmpName(c)
        let to = newTmpName(c)
        emit(c, stmt(isVar, l, name = tn, ty = lhs.ty, a = v))
        emit(c, stmt(isVar, l, name = to, ty = lhs.ty, a = lhs))
        emit(c, stmt(isAssign, l, a = lhs, b = varRef(tn, lhs.ty, l)))
        emit(c, stmt(isRelease, l, a = varRef(to, lhs.ty, l)))
        return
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
      if needsRc(lhs.ty):       # `s += x` is `s = s + x`: store the new value, then release the old one (or every append leaks)
        let tn = newTmpName(c)
        let to = newTmpName(c)
        emit(c, stmt(isVar, l, name = tn, ty = lhs.ty, a = own(c, v)))
        emit(c, stmt(isVar, l, name = to, ty = lhs.ty, a = lhs))
        emit(c, stmt(isAssign, l, a = lhs, b = varRef(tn, lhs.ty, l)))
        emit(c, stmt(isRelease, l, a = varRef(to, lhs.ty, l)))
        return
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
    if it.kind != nkRange:
      var arr = expr(c, it)
      if isMap(arr.ty):
        mapFor(c, n, arr)
        return
      if arr.ty.kind notin {tyArray, tyStr}: unsupported(it, "looping over a " & arr.ty.name & " (arrays, strings and ranges `a..b` for now)")
      let isStr = arr.ty.kind == tyStr
      let elemTy = (if isStr: intTy(8, false) else: arr.ty.elem)
      let pat = n.kids[0]
      var idxName = ""
      var valName = ""
      if pat.kind == nkName: valName = pat.text
      elif pat.kind == nkTuple and pat.kids.len == 2 and pat.kids[0].kind == nkName and pat.kids[1].kind == nkName:
        idxName = pat.kids[0].text
        valName = pat.kids[1].text
      else: unsupported(pat, "this loop pattern over an array (`x` or `i, x`)")
      let sz = sizeTy(c.target)
      pushScope(c)                 # holds the array and the position for the whole loop
      let at = newTmpName(c)
      let pos = newTmpName(c)
      emit(c, stmt(isVar, l, name = at, ty = arr.ty, a = own(c, arr)))
      track(c, at, arr.ty)
      emit(c, stmt(isVar, l, name = pos, ty = sz, a = intLit(sz, 0, l)))
      let arrRef = varRef(at, arr.ty, l)
      let posRef = varRef(pos, sz, l)
      let cnd = binary(opLt, tBool, posRef, IExpr(kind: ieBuiltin, builtin: (if isStr: bStrLen else: bArrLen), ty: sz, args: @[arrRef], loc: l), l)
      inc c.loops
      c.loopFrames.add c.frames.len
      let body = capture(c):
        pushScope(c)
        let cur = newTmpName(c)
        emit(c, stmt(isVar, l, name = cur, ty = sz, a = posRef))
        emit(c, stmt(isAssign, l, a = posRef, b = binary(opAdd, sz, posRef, intLit(sz, 1, l), l)))
        let curRef = varRef(cur, sz, l)
        if idxName.len > 0:
          reserved(pat.kids[0], idxName)
          declare(c, pat.kids[0], idxName, sz, false)
          emit(c, stmt(isVar, l, name = idxName, ty = sz, a = curRef))
        let valNode = (if pat.kind == nkName: pat else: pat.kids[1])
        let elem = (if isStr: IExpr(kind: ieBuiltin, builtin: bStrAt, ty: elemTy, loc: l, args: @[arrRef, castTo(intTy(64, true), curRef, l)])
                    else: IExpr(kind: ieArrAt, ty: elemTy, loc: l, args: @[arrRef, castTo(intTy(64, true), curRef, l)]))
        declare(c, valNode, valName, elemTy, false)
        emit(c, stmt(isVar, l, name = valName, ty = elemTy, a = own(c, elem)))
        track(c, valName, elemTy)
        for s in n.kids[2].kids: stmt(c, s)
        popScope(c)
      discard c.loopFrames.pop()
      dec c.loops
      emit(c, stmt(isWhile, l, a = cnd, body = body))
      popScope(c)
      return
    if false: unsupported(it, "looping over this (only ranges `a..b` for now)")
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
      emitReturn(c, l, nil)
    else:
      if v.kind == nkEmpty: bad(n, "this function must return a " & c.retTy.name)
      let e0 = exprRaw(c, v, c.retTy)
      let e = coerce(e0, c.retTy)
      if e.isNil: mismatch(v, "returned value", c.retTy, e0.ty)
      emitReturn(c, l, e)
  of nkBreak:
    if c.loops == 0: bad(n, "`break` outside of a loop")
    for i in countdown(c.frames.high, c.loopFrames[^1]): c.outp.add releaseStmts(c.frames[i], l)
    emit(c, stmt(isBreak, l))
  of nkContinue:
    if c.loops == 0: bad(n, "`continue` outside of a loop")
    for i in countdown(c.frames.high, c.loopFrames[^1]): c.outp.add releaseStmts(c.frames[i], l)
    emit(c, stmt(isContinue, l))
  of nkBlock: emit(c, stmt(isBlock, l, body = blockStmts(c, n)))
  of nkFn, nkStruct, nkClass, nkMacro, nkImport, nkImportC, nkAnnotated:
    bad(n, "declarations of this kind are only allowed at the top level")
  else: keepEffect(c, exprRaw(c, n))

# ---------------------------------------------------------------- functions

proc divergent(n: Node): bool =
  ## Does this node always `return` (so no value is needed at the end)?
  case n.kind
  of nkReturn: true
  of nkBlock: n.kids.len > 0 and divergent(n.kids[^1])
  of nkIf: n.kids[2].kind != nkEmpty and divergent(n.kids[1]) and divergent(n.kids[2])
  else: false

proc mangleTy(t: Ty): string =
  for ch in t.name:
    if ch.isAlphaNumeric or ch == '_': result.add ch
    elif ch == '*': result.add "P"
    elif ch == '[' : result.add "_of_"
    else: result.add "_"

const builtinNames = ["print", "sizeof", "alloc", "box", "free", "c_str", "weak", "hash", "panic", "lift", "embed", "arg_count", "arg", "str_slice", "str_from"]

const opWords = {"+": "add", "-": "sub", "*": "mul", "/": "div", "%": "mod", "&": "and", "|": "or", "^": "xor",
                 "<<": "shl", ">>": "shr", "==": "eq", "!=": "ne", "<": "lt", "<=": "le", ">": "gt", ">=": "ge",
                 "~": "not"}.toTable

proc registerOperator(c: Ctx, n: Node) =
  ## `fn +(a: A, b: B): R`: an ordinary function under a name made from the operator and the operand
  ## types, so several can coexist; `binPair` and `unaryExpr` look them up in `c.ops`.
  let op = n.text
  let ps = n.kids[0].kids
  if n.tparams.len > 0: unsupported(n, "generic operator functions")
  if ps.len notin {1, 2}: bad(n, "an operator takes one or two parameters, found " & $ps.len)
  if ps.len == 1 and op notin ["-", "~"]: bad(n, "`" & op & "` is a binary operator: it needs two parameters")
  if ps.len == 2 and op == "~": bad(n, "`~` is a unary operator: it takes one parameter")
  var tys: seq[Ty]
  for p in ps:
    if p.kids[0].kind == nkEmpty: bad(p, "parameter `" & p.text & "` needs a type")
    if p.text == "self": bad(p, "operators are written as functions outside the type", "fn " & op & "(a: Vec2, b: Vec2): Vec2")
    tys.add typeOf(c, p.kids[0])
  if not tys.anyIt(isUserTy(it)):
    bad(n, "an operator needs at least one operand of your own type (a struct, class or enum)",
        "texel does not let programs change what `" & op & "` means for numbers or strings")
  let ret = (if n.kids[1].kind == nkEmpty: tVoid else: typeOf(c, n.kids[1]))
  if op in ["==", "!=", "<", "<=", ">", ">="] and ret.kind != tyBool:
    bad(n.kids[1], "the operator `" & op & "` must return bool, not " & ret.name)
  var key = "op_" & opWords[op] & (if tys.len == 1: "1" else: "")
  for t in tys: key.add "__" & mangleTy(t)
  for o in c.ops.getOrDefault(op):
    if o.params == tys: bad(n, "the operator `" & op & "` for " & tys.mapIt(it.name).join(" and ") & " is defined twice")
  c.ops.mgetOrPut(op, @[]).add OpFn(key: key, params: tys, ret: ret)
  registerFn(c, n, key, nil)

proc userOp(c: Ctx, n: Node, op: string, a: IExpr, b: IExpr = nil): IExpr =
  ## `a <op> b` (or `<op> a` when b is nil) through a user-defined operator, or nil if there is none.
  for o in c.ops.getOrDefault(op):
    if o.params.len == (if b.isNil: 1 else: 2) and o.params[0] == a.ty and (b.isNil or o.params[1] == b.ty):
      let args = (if b.isNil: @[parkName(c, a, n.lo, n.hi)] else: @[parkName(c, a, n.lo, n.hi), parkName(c, b, n.lo, n.hi)])
      return exprRaw(c, newNode(nkCall, n.lo, n.hi, "", @[newNode(nkName, n.lo, n.hi, o.key)] & args))
  nil

proc registerFn(c: Ctx, n: Node, key: string, selfTy: Ty) =
  ## Record a function's or method's signature (types resolved with `c.tp`) and queue its body.
  reserved(n, n.text)
  if key in c.funcs: bad(n, "`" & n.text & "` is declared twice")
  if selfTy != nil and n.text == "drop":
    if selfTy.kind != tyClass: bad(n, "`drop` is for classes", "a struct is copied, so it has no single moment of destruction")
    if n.kids[0].kids.len != 1 or n.kids[1].kind != nkEmpty:
      bad(n, "`drop` takes only `self` and returns nothing", "it runs when the last reference to the object goes away")
  var sig = Sig(ret: tVoid)
  for i, p in n.kids[0].kids:
    if i == 0 and selfTy != nil:
      if p.text != "self": bad(p, "the first parameter of a method must be `self`",
                                "functions on a type itself are not supported yet")
      sig.isMethod = true
      sig.mutSelf = nfVar in p.flags
      if sig.mutSelf and selfTy.kind == tyClass:
        bad(p, "`var self` is for structs; a class method can already change its object",
            "write `self`")
      if p.kids[0].kind != nkEmpty: bad(p, "`self` takes its type from the struct; remove the annotation")
      sig.params.add ("self", (if sig.mutSelf: ptrTo(selfTy) else: selfTy))
      continue
    if p.text == "self": bad(p, "`self` can only be the first parameter of a method")
    if p.kids[0].kind == nkEmpty: bad(p, "parameter `" & p.text & "` needs a type")
    if p.kids[1].kind != nkEmpty:
      if n.tparams.len > 0: unsupported(p, "default parameter values in a generic function")
      if nfVar in p.flags or nfRef in p.flags: bad(p, "a `var` or `ref` parameter cannot have a default value")
    sig.defaults.setLen(sig.params.len)
    sig.defaults.add (if p.kids[1].kind != nkEmpty: p.kids[1] else: nil)
    let pty = typeOf(c, p.kids[0])
    if nfRef in p.flags:
      # `ref p: T`: the caller's value, lent read-only without a copy (C: `const T *p`, with `&` and `*` written for you)
      if n.tparams.len > 0: unsupported(p, "`ref` parameters in a generic function")
      if pty.kind == tyVoid or movesOnly(pty):
        bad(p.kids[0], "a `ref` parameter cannot be " & pty.name,
            (if movesOnly(pty): "an `own[T]` can be passed to a plain `T` or `ref T` parameter without giving it away" else: ""))
      sig.refs.setLen(sig.params.len)
      sig.refs.add true
      sig.ro.setLen(sig.params.len)
      sig.ro.add true
      sig.params.add (p.text, ptrTo(pty))
    elif nfVar in p.flags:
      # `var p: T`: the caller's variable itself, passed as a pointer; assignments to p change it
      if n.tparams.len > 0: unsupported(p, "`var` parameters in a generic function")
      if pty.kind == tyVoid or movesOnly(pty):
        bad(p.kids[0], "a `var` parameter cannot be " & pty.name,
            (if movesOnly(pty): "pass the `own` value itself to give it away, or its struct to change it in place" else: ""))
      sig.refs.setLen(sig.params.len)
      sig.refs.add true
      sig.params.add (p.text, ptrTo(pty))
    else:
      sig.refs.setLen(sig.params.len)
      sig.refs.add false
      sig.params.add (p.text, pty)
  if n.kids[1].kind != nkEmpty: sig.ret = typeOf(c, n.kids[1])
  let bare = selfTy != nil and selfTy.iface
  if n.kids[2].kind == nkEmpty and not bare: bad(n, "`" & n.text & "` has no body")
  if bare and n.tparams.len > 0: unsupported(n, "generic methods in an interface")
  if bare and n.text == "drop": bad(n, "an interface has no `drop`")
  if selfTy == nil and n.text == "main" and n.tparams.len == 0:
    if sig.params.len > 0: unsupported(n, "`main` with parameters")
    if sig.ret.kind != tyVoid and not (sig.ret == intTy(32, true)):
      bad(n, "`main` must return nothing or int")
  c.funcs[key] = sig
  if bare:
    c.ifaceFns.add IFunc(name: key, params: sig.params, ret: sig.ret, abstract: true, loc: locOf(c, n))
  else:
    c.items.add (n, key, selfTy, c.tp)

proc ensureResolved(c: Ctx, name: string)

proc fillType(c: Ctx, n: Node, st: Ty) =
  ## Resolve the fields (struct, class) or variants (enum) of the declaration `n` into `st`.
  proc dep(ft: Ty) =
    if ft.kind in {tyStruct, tyEnum} and ft.cname.len == 0 and ft.gname.len == 0: ensureResolved(c, ft.sname)
  if n.kind == nkEnum:
    for v in n.kids:
      reserved(v, v.text)
      for vv in st.variants:
        if vv.name == v.text: bad(v, "variant `" & v.text & "` is declared twice")
      var fields: seq[Field]
      var voids: seq[bool]
      if v.kids[0].kind == nkParams:
        for p in v.kids[0].kids:
          if p.kids[0].kind == nkEmpty: bad(p, "field `" & p.text & "` needs a type")
          if p.kids[1].kind != nkEmpty: unsupported(p, "default values for enum fields")
          for (fname, _) in fields:
            if fname == p.text: bad(p, "field `" & p.text & "` is declared twice")
          let ft = typeOf(c, p.kids[0])
          dep(ft)
          voids.add ft.kind == tyVoid
          if ft.kind != tyVoid: fields.add (p.text, ft)
      st.variants.add (v.text, fields, voids)
    if st.variants.len == 0: bad(n, "enum " & n.text & " needs at least one variant")
    return
  var defaults: seq[Node]
  if n.kind in {nkClass, nkInterface} and n.kids[0].kind != nkEmpty:
    let bases = (if n.kids[0].kind == nkTuple: n.kids[0].kids else: @[n.kids[0]])
    for b in bases:
      let sn = b.text
      if sn in c.generics: unsupported(b, "inheriting from a generic class")
      if sn notin c.structs or c.structs[sn].kind != tyClass:
        bad(b, "`" & sn & "` is not a class or an interface", "after `<` write a base class and/or interfaces")
      if sn in c.visiting or sn == n.text:
        bad(b, "`" & n.text & "` inherits from itself", "an inheritance chain must end at a class with no base")
      ensureResolved(c, sn)
      if n.kind == nkInterface and not c.structs[sn].iface:
        bad(b, "`" & sn & "` is a class: an interface can only extend interfaces", "a class lists its base class and interfaces; an interface lists interfaces")
      if c.structs[sn].iface:
        for i in st.ifaces:
          if i.sname == sn: bad(b, "`" & sn & "` is listed twice")
        st.ifaces.add c.structs[sn]
      else:
        if not st.super.isNil: bad(b, "a class can inherit from only one class", "`" & st.super.sname & "` is already its base; the rest must be interfaces")
        st.super = c.structs[sn]
        defaults = c.defaults[sn]          # inherited fields come first, with their defaults
  for m in n.kids[1 .. ^1]:
    case m.kind
    of nkFieldDecl:
      if m.kids[0].kind == nkEmpty: bad(m, "field `" & m.text & "` needs a type")
      for (fname, _) in fieldList(st):
        if fname == m.text: bad(m, "field `" & m.text & "` is declared twice (or already in the base class)")
      let ft = typeOf(c, m.kids[0])
      if movesOnly(ft) and n.kind == nkStruct:
        bad(m.kids[0], "a struct cannot hold an `own` value", "structs are copied; hold it in a class instead")
      dep(ft)
      if ft.kind == tyVoid: bad(m.kids[0], "a field cannot be void")
      st.fields.add (m.text, ft)
      defaults.add (if m.kids[1].kind == nkEmpty: nil else: m.kids[1])
    of nkFn: discard
    else: unsupported(m, "`" & kindName(m.kind) & "` inside a struct")
  if st.fields.len == 0 and st.kind == tyStruct: bad(n, "struct " & n.text & " needs at least one field")
  c.defaults[st.sname] = defaults

proc ensureResolved(c: Ctx, name: string) =
  if name in c.done: return
  let n = c.structNodes[name]
  if name in c.visiting: bad(n, "struct " & name & " contains itself", "hold a pointer instead: " & name & "*")
  c.visiting.incl name
  fillType(c, n, c.structs[name])
  c.visiting.excl name
  c.done.incl name
  if c.structs[name].iface: c.outIfaces.add c.structs[name] else: c.outStructs.add c.structs[name]

proc instantiateType(c: Ctx, at: Node, gname: string, args: seq[Ty]): Ty =
  let decl = c.generics[gname]
  if args.len != decl.tparams.len:
    bad(at, "`" & gname & "` takes " & $decl.tparams.len & " type argument(s) (" & decl.tparams.join(", ") & "), found " & $args.len)
  var names: seq[string]
  var mangled = gname
  for a in args:
    names.add a.name
    mangled.add "__" & mangleTy(a)
  if mangled in c.structs: return c.structs[mangled]
  let ty = Ty(kind: (case decl.kind
                     of nkClass: tyClass
                     of nkEnum: tyEnum
                     else: tyStruct), sname: mangled, shown: gname & "[" & names.join(", ") & "]",
              gname: gname, targs: args)
  c.structs[mangled] = ty
  let saved = c.tp
  var binding = initTable[string, Ty]()
  for i, tn in decl.tparams: binding[tn] = args[i]
  c.tp = binding
  fillType(c, decl, ty)
  if decl.kind != nkEnum:
    for m in decl.kids[1 .. ^1]:
      if m.kind == nkFn: registerFn(c, m, mangled & "__" & m.text, ty)
  c.tp = saved
  c.outStructs.add ty
  ty

proc lowerFn(c: Ctx, n: Node, key: string, selfTy: Ty, tp: Table[string, Ty]): IFunc =
  let sig = c.funcs[key]
  c.tp = tp
  c.scopes = @[c.globalScope]
  c.frames = @[]
  c.loopFrames = @[]
  pushScope(c)
  c.paramScope = c.scopes.high
  c.unsafeDepth = 0
  for i, (pn, pt) in sig.params:
    if i == 0 and sig.isMethod:
      c.scopes[^1][pn] = VarInfo(ty: selfTy, mut: sig.mutSelf, byRef: sig.mutSelf)
    elif i < sig.refs.len and sig.refs[i]:
      c.scopes[^1][pn] = VarInfo(ty: pt.elem, mut: not (i < sig.ro.len and sig.ro[i]), byRef: true)
    else:
      c.scopes[^1][pn] = VarInfo(ty: pt, mut: false)
      if movesOnly(pt): track(c, pn, pt)        # the callee owns it and frees it at the end
  c.retTy = sig.ret
  c.selfTy = selfTy
  c.tmpN = 0
  c.loops = 0
  let body = n.kids[2]
  let isRepl = c.repl != nil and key == "repl_input"
  if isRepl:
    for v in c.repl.vars:
      c.scopes[^1][v.name] = VarInfo(ty: v.ty, mut: v.mut)
      c.replSeeded.incl v.name
  let stmts = capture(c):
    if isRepl:
      for s in body.kids: stmt(c, s)
      # the variables stay alive in the session's frame; only temporaries are released here
      var keep: seq[FrameItem]
      for it in c.frames[^1]:
        if it.name notin c.scopes[^1]: keep.add it
      c.frames[^1] = keep
      c.repl.vars = @[]
      for name, info in c.scopes[^1]: c.repl.vars.add (name, info.ty, info.mut)
    elif sig.ret.kind == tyVoid:
      if body.kind == nkBlock:
        pushScope(c)
        for s in body.kids: stmt(c, s)
        popScope(c)
      else: keepEffect(c, exprRaw(c, body))
    else:
      let v = (if body.kind == nkBlock: blockValue(c, body, sig.ret) else: exprRaw(c, body, sig.ret))
      if v.ty.kind == tyVoid:
        if not divergent(body):
          bad(n, "function `" & n.text & "` must end with a value of type " & sig.ret.name,
              "make its last line an expression, or `return` a value")
      else:
        let cv = coerce(v, sig.ret)
        if cv.isNil: mismatch(body, "the value of `" & n.text & "`", sig.ret, v.ty)
        emitReturn(c, v.loc, cv)
  IFunc(name: key, params: sig.params, ret: sig.ret, body: stmts, loc: locOf(c, n))

proc snakeCase(s: string): string =
  for i, ch in s:
    if ch.isUpperAscii:
      if i > 0 and (s[i - 1].isLowerAscii or s[i - 1].isDigit): result.add '_'
      result.add ch.toLowerAscii
    else: result.add ch

proc exportable(t: Ty, isRet: bool): string =
  ## "" when `t` can cross the C ABI as it is, else why not.
  case t.kind
  of tyInt, tyFloat, tyBool: ""
  of tyVoid: (if isRet: "" else: "void is only a return type")
  of tyClass: ""
  of tyEnum: (if isPlainEnum(t): "" else: "an enum with values cannot cross the C ABI yet")
  of tyPtr: (if t.elem.kind == tyVoid: "" else: exportable(t.elem, false))
  of tyStr: "str is not a C type yet; pass a `c.char*` (or bytes and a length)"
  of tyArray: "arrays are not C types; pass a pointer and a length"
  of tyStruct: (if t.cname.len > 0: "" else: "a struct passed by value cannot cross the C ABI yet; pass a pointer")
  else: "this type cannot cross the C ABI"

proc addWrapper(c: Ctx, prog: IProgram, taken: var HashSet[string], at: Node, cname: string,
                params: seq[Param], ret: Ty, target: string, release = false, ctor: Ty = nil) =
  ## (a top-level proc: closures and the `capture` template do not mix)
  let l = Loc(file: prog.file, line: 1)
  block wrapper:
      if cname in taken: bad(at, "the exported name `" & cname & "` is used twice")
      taken.incl cname
      for (pn, pt) in params:
        let why = exportable(pt, false)
        if why.len > 0: bad(at, "`" & cname & "`: parameter `" & pn & "` cannot be exported: " & why)
      let why = exportable(ret, true)
      if why.len > 0: bad(at, "`" & cname & "` cannot be exported: its result " & why)
      var args: seq[IExpr]
      for (pn, pt) in params: args.add varRef(pn, pt, l)
      var body: seq[IStmt]
      if release: body.add stmt(isRelease, l, a = args[0])
      elif not ctor.isNil:
        # fields without a default are parameters; the others take their default value
        c.scopes = @[initTable[string, VarInfo]()]
        c.frames = @[@[]]
        c.loopFrames = @[]
        c.tp = initTable[string, Ty]()
        body = capture(c):
          var vals: seq[IExpr]
          var next = 0
          for k, f in fieldList(ctor):
            let d = c.defaults[ctor.sname][k]
            if d.isNil:
              vals.add own(c, args[next])
              inc next
            else: vals.add ownedExpr(c, d, f.ty)
          emit(c, stmt(isReturn, l, a = IExpr(kind: ieNew, ty: ctor, args: vals, loc: l, owned: true)))
      else:
        let call = call(target, ret, args, l)
        if ret.kind == tyVoid: body.add stmt(isExpr, l, a = call)
        else: body.add stmt(isReturn, l, a = call)
      prog.funcs.add IFunc(name: "export:" & cname, cname: cname, params: params, ret: ret, body: body, loc: l)

proc buildExports(c: Ctx, prog: IProgram, nodes: seq[Node]) =
  ## `@export`: public C wrappers around functions, and around classes as opaque handles
  ## (`name_new`, `name_<method>`, `name_release`).
  var taken: HashSet[string]
  for n in nodes:
    if n.kind == nkFn:
      let sig = c.funcs[n.text]
      addWrapper(c, prog, taken, n, n.text, sig.params, sig.ret, n.text)
    else:
      let ct = c.structs[n.text]
      let base = snakeCase(n.text)
      var ctorParams: seq[Param]
      for k, f in fieldList(ct):
        if c.defaults[ct.sname][k].isNil: ctorParams.add (f.name, f.ty)
      addWrapper(c, prog, taken, n, base & "_new", ctorParams, ct, "", ctor = ct)
      for m in n.kids[1 .. ^1]:
        if m.kind != nkFn or m.text.startsWith("_"): continue
        let sig = c.funcs[n.text & "__" & m.text]
        addWrapper(c, prog, taken, m, base & "_" & m.text, sig.params, sig.ret, n.text & "__" & m.text)
      addWrapper(c, prog, taken, n, base & "_release", @[("self", ct)], tVoid, "", release = true)

proc cloneNode(n: Node): Node =
  result = Node(kind: n.kind, text: n.text, lo: n.lo, hi: n.hi, flags: n.flags, tparams: n.tparams)
  for k in n.kids: result.kids.add cloneNode(k)

proc desugarFlags(c: Ctx, tree: Node) =
  ## `flags Perm` (names on the lines below) is a struct holding a `uint32_t` of bits, with operators `| & ^ ~ ==` and
  ## the methods `has`, `any`, `is_empty` and `names`; `Perm.Read` is the value with that flag's bit set. Written as
  ## texel source and parsed, so both backends need nothing new.
  var res: seq[Node]
  for n in tree.kids:
    if n.kind != nkEnum or nfFlags notin n.flags:
      res.add n
      continue
    if n.tparams.len > 0: unsupported(n, "generic flags")
    if n.kids.len > 32: bad(n, "`flags " & n.text & "` has " & $n.kids.len & " names", "at most 32 fit in one value")
    var names: seq[string]
    for v in n.kids:
      if v.kids[0].kind != nkEmpty: bad(v, "a flag carries no values", "use `enum` for variants with fields")
      if v.text in names: bad(v, "flag `" & v.text & "` is declared twice")
      names.add v.text
    let T = n.text
    var src = "struct " & T & "\n  bits: uint32_t = 0\n"
    src.add "  fn has(self, f: " & T & "): bool = (self.bits & f.bits) == f.bits\n"
    src.add "  fn any(self, f: " & T & "): bool = (self.bits & f.bits) != 0\n"
    src.add "  fn is_empty(self): bool = self.bits == 0\n"
    src.add "  fn names(self): str\n    var parts: array[str] = []\n"
    for i, nm in names:
      src.add "    if (self.bits & " & $(1'u64 shl i) & "u) != 0\n      parts.push(\"" & nm & "\")\n"
    src.add "    parts.join(\"|\")\n"
    for op in ["|", "&", "^"]:
      src.add "fn " & op & "(a: " & T & ", b: " & T & "): " & T & " = " & T & "(bits: a.bits " & op & " b.bits)\n"
    let mask = (1'u64 shl names.len) - 1
    src.add "fn ~(a: " & T & "): " & T & " = " & T & "(bits: ~a.bits & " & $mask & "u)\n"
    src.add "fn ==(a: " & T & ", b: " & T & "): bool = a.bits == b.bits\n"
    let m = parseModule(src)
    for k in m.kids:
      setSpan(k, n.lo, n.hi)
      res.add k
    c.flagSets[T] = names
  tree.kids = res

proc liftNested(tree: Node) =
  ## A function declared inside another is an ordinary top-level function named `outer__inner`; every use of its name inside
  ## the outer function (and inside itself) is renamed. It cannot see the outer function's variables: for that, write a
  ## closure. (Shortcut: the rename is by name, so a local variable called like a nested function is renamed too.)
  var lifted: seq[Node]
  proc rename(n: Node, from0, to: string) =
    if n.kind == nkName and n.text == from0: n.text = to
    for k in n.kids: rename(k, from0, to)
  proc collect(owner: string, body: Node) =
    # take each nested function out of `body` (any depth of blocks), lift it, then do the same inside it
    var found: seq[Node]
    proc walk(n: Node) =
      var i = 0
      while i < n.kids.len:
        if n.kids[i].kind == nkFn:
          found.add n.kids[i]
          n.kids.delete(i)
        else:
          walk(n.kids[i])
          inc i
    walk(body)
    for g in found:
      let old = g.text
      let name = owner & "__" & old
      rename(body, old, name)
      for h in found: rename(h, old, name)
      g.text = name
      lifted.add g
    for g in found:
      if g.kids.len > 2 and g.kids[2].kind != nkEmpty: collect(g.text, g.kids[2])
  for n in tree.kids:
    var d = n
    if d.kind == nkAnnotated: d = d.kids[^1]
    case d.kind
    of nkFn:
      if d.tparams.len == 0 and d.kids.len > 2 and d.kids[2].kind != nkEmpty: collect(d.text, d.kids[2])
    of nkStruct, nkClass:
      if d.tparams.len == 0:
        for m in d.kids[1 .. ^1]:
          if m.kind == nkFn and m.tparams.len == 0 and m.kids.len > 2 and m.kids[2].kind != nkEmpty:
            collect(d.text & "__" & m.text, m.kids[2])
    else: discard
  tree.kids.add lifted

proc addInterfaceDefaults(tree: Node) =
  ## An interface method written with a body is a default: every class that lists the interface (directly, or through
  ## an interface that extends it) and has no method of that name, its own or a base class's, gets a copy of it, so the
  ## rest of the compiler sees an ordinary method. A class that defines the method keeps its own.
  var classes, ifaces: Table[string, Node]
  for n in tree.kids:
    if n.kind == nkClass and n.tparams.len == 0: classes[n.text] = n
    elif n.kind == nkInterface: ifaces[n.text] = n
  proc basesOf(n: Node): seq[string] =
    if n.kids[0].kind == nkEmpty: @[]
    elif n.kids[0].kind == nkTuple: n.kids[0].kids.mapIt(it.text)
    else: @[n.kids[0].text]
  proc closure(name: string, acc: var seq[string]) =
    if name notin ifaces or name in acc: return
    acc.add name
    for b in basesOf(ifaces[name]): closure(b, acc)
  proc has(cn, m: string): bool =
    var cur = cn
    for _ in 0 .. 64:
      if cur notin classes: return false
      for k in classes[cur].kids[1 .. ^1]:
        if k.kind == nkFn and k.text == m: return true
      var next = ""
      for b in basesOf(classes[cur]):
        if b in classes: next = b
      cur = next
    false
  var done: HashSet[string]
  proc fill(name: string) =
    if name in done: return
    done.incl name
    let n = classes[name]
    for b in basesOf(n):
      if b in classes: fill(b)                      # a base class first: it may already have the default
    var ifs: seq[string]
    for b in basesOf(n): closure(b, ifs)
    var given: Table[string, string]
    for iname in ifs:
      for m in ifaces[iname].kids[1 .. ^1]:
        if m.kind != nkFn or m.kids[2].kind == nkEmpty: continue
        if m.text in given:
          if given[m.text] != iname:
            bad(n, "class " & n.text & " gets a default `" & m.text & "` from both " & given[m.text] & " and " & iname,
                "define `" & m.text & "` in the class to choose")
          continue
        if has(name, m.text): continue
        given[m.text] = iname
        n.kids.add cloneNode(m)
  for name in toSeq(classes.keys): fill(name)

proc lowerModule*(sm: SourceMap, file: string, tree: Node, target = Target(ptrBits: 64),
                  includeDirs: seq[string] = @[], cflags: seq[string] = @[], repl: ReplInfo = nil): IProgram =
  ## Check a parsed program (all its modules already merged) and lower it.
  ## Raises TexelError on the first problem.
  var c = Ctx(sm: sm, file: file, target: target, includeDirs: includeDirs, cflags: cflags, repl: repl)
  var prog = IProgram(file: file, target: target)
  if repl != nil:
    c.closures = repl.closures
    c.lamN = repl.lamN
  var tree = tree
  var exportedNodes: seq[Node]      # `@export` declarations, in source order
  var nogcFns: HashSet[string]      # `@nogc` functions and methods (`Class__method`)
  var nogcGeneric: HashSet[string]  # `@nogc` generic functions: all their instances
  block unwrap:                     # attributes: `@export` is recorded, `@cabi` is a no-op for now
    var decls: seq[Node]
    for n in tree.kids:
      if n.kind != nkAnnotated:
        decls.add n
        continue
      let d = n.kids[^1]
      if d.kind notin {nkFn, nkClass}: unsupported(n, "attributes on this declaration")
      for a in n.kids[0 ..< ^1]:
        case a.text
        of "export":
          if d.tparams.len > 0: bad(a, "a generic declaration cannot be exported", "export a version for one type")
          exportedNodes.add d
        of "cabi": discard
        of "nogc":
          if d.kind != nkFn: bad(a, "@nogc applies to a function or a method")
          if d.tparams.len > 0: nogcGeneric.incl d.text      # every copy made for a type
          else: nogcFns.incl d.text
        else: unsupported(a, "the attribute @" & a.text)
      decls.add d
    # attributes on methods: `@nogc` before a `fn` inside a class
    for d in decls:
      if d.kind notin {nkClass, nkStruct}: continue
      for i in 1 ..< d.kids.len:
        let m = d.kids[i]
        if m.kind != nkAnnotated: continue
        let fnNode = m.kids[^1]
        if fnNode.kind != nkFn: unsupported(m, "attributes on this member")
        for a in m.kids[0 ..< ^1]:
          if a.text != "nogc": bad(a, "only @nogc can be written on a method", "@export goes on the whole class")
          if d.tparams.len > 0: unsupported(a, "@nogc in a generic class")
          nogcFns.incl d.text & "__" & fnNode.text
        d.kids[i] = fnNode
    tree = Node(kind: tree.kind, kids: decls, lo: tree.lo, hi: tree.hi)
  for (nm, g, v) in [("ok", "Result", "ok"), ("err", "Result", "err"),   # from std/prelude
                     ("some", "Option", "some"), ("none", "Option", "none")]:
    c.variantAlias[nm] = (g, v)
  const typeNames = ["int", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t",
                     "uint32_t", "uint64_t", "size_t", "bool", "double", "float", "void", "str", "array"]
  desugarFlags(c, tree)
  addInterfaceDefaults(tree)
  liftNested(tree)
  # 1. type names, so fields and signatures can refer to any of them
  for n in tree.kids:
    case n.kind
    of nkStruct, nkClass, nkEnum, nkInterface:
      reserved(n, n.text)
      if n.text in typeNames or n.text in c.structNodes or n.text in c.generics:
        bad(n, "the type name `" & n.text & "` is already taken")
      if n.kind == nkStruct and n.kids[0].kind != nkEmpty:
        bad(n.kids[0], "only a class can inherit", "write `class " & n.text & " < Base` to use a class")
      if n.kind == nkInterface and n.tparams.len > 0: unsupported(n, "generic interfaces")
      if n.kind == nkClass and n.tparams.len > 0 and n.kids[0].kind != nkEmpty:
        unsupported(n.kids[0], "inheritance in a generic class")
      if n.tparams.len > 0:
        c.generics[n.text] = n
        continue
      c.structNodes[n.text] = n
      c.structs[n.text] = Ty(kind: (case n.kind
                                    of nkClass, nkInterface: tyClass
                                    of nkEnum: tyEnum
                                    else: tyStruct), sname: n.text, iface: n.kind == nkInterface)
    of nkFn:
      if n.tparams.len > 0: c.genericFns[n.text] = n
    of nkConst:
      let cn = n.kids[0].text
      reserved(n, cn)
      if cn in c.consts or cn in c.structNodes or cn in c.generics:
        bad(n, "the name `" & cn & "` is already defined")
      c.consts[cn] = n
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
    of nkVar:
      reserved(n, n.kids[0].text)
      if n.kids[0].text in c.consts or n.kids[0].text in c.structNodes or n.kids[0].text in c.generics or
         c.globalDecls.anyIt(it.kids[0].text == n.kids[0].text):
        bad(n, "the name `" & n.kids[0].text & "` is already defined")
      c.globalDecls.add n
    of nkLet: bad(n, "a top-level `let` is not supported", "write `const` for a number, bool or string constant, or `var` for a variable")
    else: bad(n, "only functions, structs, constants, variables and C imports are supported at the top level for now")
  # 2. struct fields, in dependency order (a struct holds earlier structs by value)
  for n in tree.kids:
    if n.kind in {nkStruct, nkClass, nkEnum, nkInterface} and n.tparams.len == 0: ensureResolved(c, n.text)
  # top-level variables: their type is written, or follows from a literal; `__init_globals` assigns the initial values
  var initBody: seq[Node]
  for n in c.globalDecls:
    let name = n.kids[0].text
    var ty: Ty = nil
    if n.kids[1].kind != nkEmpty: ty = typeOf(c, n.kids[1])
    elif n.kids[2].kind != nkEmpty:
      case n.kids[2].kind
      of nkInt: ty = intTy(32, true)
      of nkFloat: ty = tF64
      of nkStr: ty = tStr
      of nkBool: ty = tBool
      else: discard
    if ty.isNil: bad(n, "the type of the variable `" & name & "` is not known", "write it: `var " & name & ": T = ...`")
    if ty.kind in {tyVoid, tyOwn}: bad(n, "a top-level variable cannot be " & ty.name)
    c.globalScope[name] = VarInfo(ty: ty, mut: true, global: true)
    prog.globals.add (name, ty)
    if n.kids[2].kind != nkEmpty:
      initBody.add newNode(nkAssign, n.lo, n.hi, "=", @[newNode(nkName, n.lo, n.hi, name), n.kids[2]])
  if prog.globals.len > 0:
    let at = c.globalDecls[0]
    let initFn = newNode(nkFn, at.lo, at.hi, "__init_globals",
                         @[newNode(nkParams, at.lo, at.lo), empty(at.lo), newNode(nkBlock, at.lo, at.hi, "", initBody)])
    registerFn(c, initFn, "__init_globals", nil)
  # 3. function and method signatures
  for n in tree.kids:
    case n.kind
    of nkFn:
      if n.text in builtinNames: bad(n, "`" & n.text & "` is a built-in function")
      if n.text in c.structs or n.text in c.generics: bad(n, "`" & n.text & "` is already a type")
      if n.text.len > 0 and not (n.text[0].isAlphaAscii or n.text[0] == '_'): registerOperator(c, n)
      elif n.tparams.len == 0: registerFn(c, n, n.text, nil)
    of nkStruct, nkClass, nkInterface:
      if n.tparams.len == 0:
        for m in n.kids[1 .. ^1]:
          if m.kind == nkFn: registerFn(c, m, n.text & "__" & m.text, c.structs[n.text])
    else: discard
  # an override must have the signature of what it overrides
  for n in tree.kids:
    if n.kind != nkClass or n.tparams.len > 0 or n.kids[0].kind == nkEmpty or c.structs[n.text].super.isNil: continue
    let ct = c.structs[n.text]
    for m in n.kids[1 .. ^1]:
      if m.kind != nkFn: continue
      let up = findMethod(c, ct.super, m.text)
      if up == "": continue
      let mine = c.funcs[n.text & "__" & m.text]
      let theirs = c.funcs[up]
      var same = mine.params.len == theirs.params.len and mine.ret == theirs.ret
      if same:
        for i in 1 ..< mine.params.len:
          if not (mine.params[i].ty == theirs.params[i].ty): same = false
      if not same:
        bad(m, "`" & m.text & "` overrides " & up.replace("__", ".") & " with a different signature",
            "an override must take the same parameter types and return the same type; rename it if it is a different method")
  # an interface that extends others: every method name must come from one place
  for n in tree.kids:
    if n.kind != nkInterface: continue
    var owner: Table[string, string]
    for m in n.kids[1 .. ^1]: owner[m.text] = n.text
    for p in ifaceClosure(c.structs[n.text]):
      for mNode in c.structNodes[p.sname].kids[1 .. ^1]:
        if mNode.text in owner:
          bad(n, "`" & mNode.text & "` is in both " & owner[mNode.text] & " and " & p.sname,
              "an interface that extends others cannot repeat a method or take the same name from two parents")
        owner[mNode.text] = p.sname
  # a class must provide every method of the interfaces it lists (or inherits the listing of)
  for n in tree.kids:
    if n.kind != nkClass or n.tparams.len > 0: continue
    let ct = c.structs[n.text]
    for ifc in ifaceClosure(ct):
      for mNode in c.structNodes[ifc.sname].kids[1 .. ^1]:
        let m = mNode.text
        let want = c.funcs[ifc.sname & "__" & m]
        var hint = "fn " & m & "(self"
        for i in 1 ..< want.params.len: hint.add ", " & want.params[i].name & ": " & want.params[i].ty.name
        hint.add ")" & (if want.ret.kind == tyVoid: "" else: ": " & want.ret.name)
        let key = findMethod(c, ct, m)
        if key == "":
          bad(n, "class " & n.text & " does not implement " & ifc.sname & "." & m, "add `" & hint & "` to the class")
        let have = c.funcs[key]
        var same = have.params.len == want.params.len and have.ret == want.ret
        if same:
          for i in 1 ..< have.params.len:
            if not (have.params[i].ty == want.params[i].ty): same = false
        if not same:
          bad(n, "`" & m & "` in class " & n.text & " does not match " & ifc.sname & "." & m,
              "the interface asks for `" & hint & "`")
  var k = 0
  while k < c.items.len:      # lowering may instantiate more types and functions
    let it = c.items[k]
    inc k
    prog.funcs.add lowerFn(c, it.node, it.key, it.selfTy, it.tp)
  if prog.globals.len > 0:
    # `main` becomes `tx_user_main`; the new `main` sets the globals up, runs it, and releases what the globals hold
    for f in prog.funcs:
      if f.name == "main":
        f.name = "tx_user_main"
        let l = f.loc
        var body = @[stmt(isExpr, l, a = call("__init_globals", tVoid, @[], l))]
        if f.ret.kind == tyVoid: body.add stmt(isExpr, l, a = call("tx_user_main", tVoid, @[], l))
        else: body.add stmt(isVar, l, name = "tx_result", ty = f.ret, a = call("tx_user_main", f.ret, @[], l))
        for i in countdown(prog.globals.high, 0):
          if needsRc(prog.globals[i].ty): body.add stmt(isRelease, l, a = varRef(prog.globals[i].name, prog.globals[i].ty, l))
        if f.ret.kind != tyVoid: body.add stmt(isReturn, l, a = varRef("tx_result", f.ret, l))
        prog.funcs.add IFunc(name: "main", ret: f.ret, body: body, loc: l)
        break
  prog.structs = c.outStructs
  prog.ifaces = c.outIfaces
  prog.funcs.add c.ifaceFns
  prog.funcs.add c.lambdas
  prog.closures = c.closures
  if repl != nil:
    prog.funcs.add repl.lams
    for f in c.lambdas:
      if f.name.startsWith("tx_lam"): repl.lams.add f
    repl.closures = c.closures
    repl.lamN = c.lamN
  checkNoGc(prog, nogcFns, nogcGeneric)
  buildExports(c, prog, exportedNodes)
  prog
