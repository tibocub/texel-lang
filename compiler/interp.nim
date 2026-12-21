## The interpreter backend: runs the typed IR directly, with no C compiler.
##
## It is the second implementation of the semantics that `backend_c.nim` writes out as C, so
## both are held to one rule: **every IR node kind is handled by a `case` without an `else`**
## (adding a node to `ir.nim` stops both backends from compiling until each handles it), and
## `tests/programs/` runs every program through both and compares the results.
##
## Values (`Val`) are tagged. Structs and payload-carrying enums are `Cells` copied whenever they
## are read from a place (value semantics, as in C). Classes, arrays and closures are objects with
## the same reference counts the C runtime keeps, so a `drop` runs at the same moment, weak
## references see the same object die, and the leak check counts the same things. A pointer is a
## cell and an offset (the address of a local, a field, an element, or of memory from `alloc`).
##
## C calls go through libffi (`ffi.nim`). Memory the interpreter owns is typed cells, not bytes, so a
## pointer to it is copied into a real C buffer for the length of one call and copied back afterwards
## (`pinPtr`/`unpin`); a pointer that comes from C is kept as a raw address (`Val.raw`), which the
## program can pass back to C, compare, and read or write one element at a time. Callbacks (`fnptr`
## passed to C) become libffi closures that call back into the interpreter.
##
## Not supported (clear error when reached): pointer casts that reinterpret interpreter memory as
## another type (`Arena`), writing a struct field through a raw C pointer, C memory that C keeps and
## reads later from a pointer to interpreter memory. Listed in docs/ARCHITECTURE.md.
import std/[tables, strutils, os, math]
import ir, ffi

type
  TxPanic* = object of CatchableError
    where*: string                ## "file:line", as the C runtime prints it
  TxUnsupported* = object of CatchableError

  VK = enum vkInt, vkFloat, vkStr, vkObj, vkArr, vkClo, vkAgg, vkPtr, vkFn
  Cells = ref object
    d: seq[Val]
    homog: bool                   ## all elements have one type (from `alloc` or an array): C may see more than one
    ro: bool                      ## a snapshot of C memory taken for a field access: writing it would be lost
    rawAddr: uint                 ## a one-element snapshot of the C object at this address, written through on store
    rawTy: Ty
  Obj = ref object
    rc, weak: int
    cls: Ty                       ## the plain class
    cells: Cells
  Arr = ref object
    rc: int
    cells: Cells
  Clo = ref object
    rc: int
    id: int
    caps: seq[Val]
  Val = object
    case k: VK
    of vkInt: i: int64
    of vkFloat: f: float64
    of vkStr: s: string
    of vkObj: o: Obj
    of vkArr: a: Arr
    of vkClo: c: Clo
    of vkAgg: g: Cells
    of vkPtr:
      p: Cells
      off: int
      raw: uint                   ## when p is nil: an address in C memory (0 is NULL)
    of vkFn: fn: string

  Frame = ref object
    cells: Cells
    names: seq[tuple[n: string, i: int, ty: Ty]]
    ret: Val
    fnName: string                ## for the debugger
    file: string
    line: int                     ## the statement it is running
  Flow = enum fNext, fBreak, fCont, fRet

  Pending = tuple[v: Val, t: Ty]

  DbgMode* = enum dmRun, dmStep, dmNext, dmFinish
  Debugger* = ref object
    ## A debugging session: where to stop, and what to call when stopped (see compiler/dbg.nim for the prompt).
    breaks*: seq[tuple[file: string, line: int]]
    fnBreaks*: seq[string]        ## stop at the first statement of these functions
    mode*: DbgMode
    depth*: int                   ## the call depth `next` and `finish` count from
    stopNext: bool
    sel*: int                     ## the frame the user looks at: 0 is the innermost
    inStop: bool
    stopAtAbort*: bool            ## stop (to look around) when the program aborts
    quit*: bool                   ## the user ended the session from a stop
    onStop*: proc (why: string): bool    ## false: end the program
  TxQuit* = object of CatchableError

  Session* = ref object
    ## What outlives one run: the program, the output sinks and the leak count. The REPL keeps one
    ## frame between inputs.
    prog: IProgram
    funcs: Table[string, IFunc]
    classes: Table[string, Ty]
    sinks: seq[string]
    live: int
    inDrop: bool
    pending: seq[Pending]
    args: seq[string]
    capture*: bool                ## collect stdout in `captured` instead of printing it
    captured*: string
    frame: Frame
    depth: int
    stack: seq[Frame]             ## the calls in progress, outermost first
    dbg: Debugger

var S: Session

proc vi(i: int64): Val = Val(k: vkInt, i: i)
proc vb(b: bool): Val = Val(k: vkInt, i: (if b: 1 else: 0))
proc vf(f: float64): Val = Val(k: vkFloat, f: f)
proc vs(s: string): Val = Val(k: vkStr, s: s)
proc nullObj(): Val = Val(k: vkObj, o: nil)

proc locText(l: Loc): string = l.file & ":" & $l.line

proc dbgAbort(msg: string, l: Loc)

proc panic(msg: string, l: Loc) {.noreturn.} =
  dbgAbort(msg, l)
  raise (ref TxPanic)(msg: msg, where: locText(l))

proc panicAt(msg, where: string) {.noreturn.} =
  raise (ref TxPanic)(msg: msg, where: where)

proc unsupported(what: string, l: Loc) {.noreturn.} =
  raise (ref TxUnsupported)(msg: what & " is not supported by the interpreter yet (" & locText(l) &
                            "); run the program compiled with `texel run`")

# ------------------------------------------------------------------ output

proc putStr(s: string) =
  if S.sinks.len > 0: S.sinks[^1].add s
  elif S.capture: S.captured.add s
  else: stdout.write s

proc cFormat(digits: int, v: float64): string =
  ## C's own formatting, so the digits are the ones the compiled program prints
  var buf: array[512, char]
  proc snprintf(buf: cstring, n: csize_t, fmt: cstring): cint {.importc, header: "<stdio.h>", varargs.}
  let n =
    if digits >= 0: snprintf(cast[cstring](addr buf[0]), 512, "%.*f", cint(digits), cdouble(v))
    else: snprintf(cast[cstring](addr buf[0]), 512, "%g", cdouble(v))
  if n < 512: return $cast[cstring](addr buf[0])
  var big = newString(n + 1)
  if digits >= 0: discard snprintf(cstring(big), csize_t(n + 1), "%.*f", cint(digits), cdouble(v))
  else: discard snprintf(cstring(big), csize_t(n + 1), "%g", cdouble(v))
  big.setLen(n)
  big

# ------------------------------------------------------------------ values

proc zeroOf(t: Ty): Val

proc zeroCells(fs: seq[Field]): Cells =
  result = Cells()
  for f in fs: result.d.add zeroOf(f.ty)

proc zeroOf(t: Ty): Val =
  case t.kind
  of tyVoid, tyBool, tyInt: vi(0)
  of tyFloat: vf(0.0)
  of tyStr: vs("")
  of tyClass, tyWeak: nullObj()
  of tyArray: Val(k: vkArr, a: nil)
  of tyClosure: Val(k: vkClo, c: nil)
  of tyPtr, tyOwn: Val(k: vkPtr, p: nil, off: 0)
  of tyFn: Val(k: vkFn, fn: "")
  of tyStruct: Val(k: vkAgg, g: zeroCells(t.fields))
  of tyEnum:
    if isPlainEnum(t): vi(0)
    else:
      let c = Cells(d: @[vi(0)])
      if t.variants.len > 0:
        for f in t.variants[0].fields: c.d.add zeroOf(f.ty)
      Val(k: vkAgg, g: c)

proc copyVal(v: Val): Val =
  if v.k != vkAgg: return v
  let c = Cells(d: newSeq[Val](v.g.d.len))
  for i, x in v.g.d: c.d[i] = copyVal(x)
  Val(k: vkAgg, g: c)

proc fieldIndex(t: Ty, name: string): int =
  var i = 0
  for (n, _) in fieldList(t):
    if n == name: return i
    inc i
  raise newException(ValueError, "interpreter: no field " & name & " in " & t.sname)

proc structIndex(t: Ty, name: string): int =
  for i, f in t.fields:
    if f.name == name: return i
  raise newException(ValueError, "interpreter: no field " & name & " in " & t.sname)

proc variantField(t: Ty, vi: int, name: string): int =
  for j, f in t.variants[vi].fields:
    if f.name == name: return j + 1
  raise newException(ValueError, "interpreter: no variant field " & name)

# ------------------------------------------------------------------ reference counting
# The same rules as runtime/rt.h: count 1 at birth, release at 0 runs the drop, drops met while a
# drop runs are queued and run last-in first-out, memory lives until no weak reference is left.

proc release(t: Ty, v: Val)
proc retain(t: Ty, v: Val)
proc callFn(fn: IFunc, args: seq[Val]): Val

proc retain(t: Ty, v: Val) =
  case t.kind
  of tyClass: (if v.o != nil: inc v.o.rc)
  of tyArray: (if v.a != nil: inc v.a.rc)
  of tyClosure: (if v.c != nil: inc v.c.rc)
  of tyWeak: (if v.o != nil: inc v.o.weak)
  of tyOwn: raise newException(ValueError, "interpreter: an own value was copied")
  of tyStruct:
    if t.cname.len == 0:
      for i, f in t.fields:
        if needsRc(f.ty): retain(f.ty, v.g.d[i])
  of tyEnum:
    if not isPlainEnum(t):
      let tag = int(v.g.d[0].i)
      for j, f in t.variants[tag].fields:
        if needsRc(f.ty): retain(f.ty, v.g.d[j + 1])
  else: discard

proc dropHooks(o: Obj) =
  var anc = o.cls
  var any = false
  while not anc.isNil:
    if (anc.sname & "__drop") in S.funcs: any = true
    anc = anc.super
  if not any: return
  o.rc = 1                         # the object counts as alive while its hooks run
  anc = o.cls
  while not anc.isNil:
    let nm = anc.sname & "__drop"
    if nm in S.funcs: discard callFn(S.funcs[nm], @[Val(k: vkObj, o: o)])
    anc = anc.super
  if o.rc != 1: panicAt("an object was kept alive by its drop method", "drop")
  o.rc = 0

proc runDrop(t: Ty, v: Val) =
  case t.kind
  of tyClass:
    let o = v.o
    inc o.weak
    dropHooks(o)
    var i = 0
    for (_, ft) in fieldList(o.cls):
      if needsRc(ft): release(ft, o.cells.d[i])
      inc i
    dec o.weak
    o.cells.d.setLen(0)             # so Nim does not free a long chain of objects by recursion
    if o.weak == 0: dec S.live
  of tyArray:
    for e in v.a.cells.d: (if needsRc(t.elem): release(t.elem, e))
    v.a.cells.d.setLen(0)
    dec S.live
  of tyClosure:
    let cl = S.prog.closures[v.c.id - 1]
    for k, f in cl.captures:
      if needsRc(f.ty): release(f.ty, v.c.caps[k])
    v.c.caps.setLen(0)
    dec S.live
  else: discard

proc releaseRc(t: Ty, v: Val, rc: var int) =
  dec rc
  if rc != 0: return
  if S.inDrop:
    S.pending.add (v, t)
    return
  S.inDrop = true
  runDrop(t, v)
  while S.pending.len > 0:
    let p = S.pending.pop()
    runDrop(p.t, p.v)
  S.inDrop = false

proc release(t: Ty, v: Val) =
  case t.kind
  of tyClass:
    if v.o != nil: releaseRc(t, v, v.o.rc)
  of tyArray:
    if v.a != nil: releaseRc(t, v, v.a.rc)
  of tyClosure:
    if v.c != nil: releaseRc(t, v, v.c.rc)
  of tyWeak:
    if v.o != nil:
      dec v.o.weak
      if v.o.weak == 0 and v.o.rc == 0: dec S.live
  of tyOwn:
    if v.p != nil and needsRc(t.elem): release(t.elem, v.p.d[v.off])
  of tyStruct:
    if t.cname.len == 0:
      for i, f in t.fields:
        if needsRc(f.ty): release(f.ty, v.g.d[i])
  of tyEnum:
    if not isPlainEnum(t):
      let tag = int(v.g.d[0].i)
      for j, f in t.variants[tag].fields:
        if needsRc(f.ty): release(f.ty, v.g.d[j + 1])
  else: discard

# ------------------------------------------------------------------ integers

proc wrapInt(v: int64, t: Ty): int64 =
  if t.kind == tyBool: return (if v != 0: 1 else: 0)
  if t.bits >= 64: return v
  let m = (1'u64 shl t.bits) - 1
  let u = cast[uint64](v) and m
  if t.signed:
    let sign = 1'u64 shl (t.bits - 1)
    if (u and sign) != 0: return cast[int64](u or not m)
  cast[int64](u)

proc intMin(t: Ty): int64 = (if t.bits >= 64: low(int64) else: -(1'i64 shl (t.bits - 1)))
proc intMax(t: Ty): int64 = (if t.bits >= 64: high(int64) else: (1'i64 shl (t.bits - 1)) - 1)

proc f2i(x: float64, t: Ty, l: Loc): int64 =
  let bad = "float does not fit the integer type"
  if t.signed:
    if t.bits == 64:
      if not (x >= -9223372036854775808.0 and x < 9223372036854775808.0): panic(bad, l)
      return int64(x)
    if not (x > float64(intMin(t)) - 1.0 and x < float64(intMax(t)) + 1.0): panic(bad, l)
    return int64(x)
  if t.bits == 64:
    if not (x > -1.0 and x < 18446744073709551616.0): panic(bad, l)
    return cast[int64](uint64(x))
  let hi = float64((1'u64 shl t.bits) - 1)
  if not (x > -1.0 and x < hi + 1.0): panic(bad, l)
  int64(x)

proc ovf(l: Loc) {.noreturn.} = panic("integer overflow", l)

proc satInt(op: Op, a, b: int64, t: Ty): int64 =
  ## `+|` `-|` `*|`: the result stops at the type's minimum or maximum (rt.h `tx_sadd_*` and friends)
  if t.signed:
    if t.bits < 64:
      let r = (case op
               of opSAdd: a + b
               of opSSub: a - b
               else: a * b)
      return max(intMin(t), min(intMax(t), r))
    case op
    of opSAdd:
      if b > 0 and a > high(int64) - b: return high(int64)
      if b < 0 and a < low(int64) - b: return low(int64)
      return a + b
    of opSSub:
      if b < 0 and a > high(int64) + b: return high(int64)
      if b > 0 and a < low(int64) + b: return low(int64)
      return a - b
    else:
      var ov: bool
      if a > 0: ov = (if b > 0: a > high(int64) div b else: b < low(int64) div a)
      else: ov = (if b > 0: a < low(int64) div b else: (a != 0 and b < high(int64) div a))
      if ov: return (if (a < 0) != (b < 0): low(int64) else: high(int64))
      return a * b
  let ua = cast[uint64](a)
  let ub = cast[uint64](b)
  let mx = (if t.bits >= 64: high(uint64) else: (1'u64 shl t.bits) - 1)
  case op
  of opSAdd:
    let r = ua + ub
    cast[int64]((if r < ua or r > mx: mx else: r))
  of opSSub: cast[int64]((if ua < ub: 0'u64 else: ua - ub))
  else: cast[int64]((if ua != 0 and ub > mx div ua: mx else: ua * ub))

proc arithInt(op: Op, a, b: int64, t: Ty, l: Loc): int64 =
  ## integer + - * / % and the shifts, with the checks of rt.h
  if t.signed:
    case op
    of opAdd, opSub, opMul:
      if t.bits == 64:
        var r: int64
        case op
        of opAdd:
          if (b > 0 and a > high(int64) - b) or (b < 0 and a < low(int64) - b): ovf(l)
          r = a + b
        of opSub:
          if (b < 0 and a > high(int64) + b) or (b > 0 and a < low(int64) + b): ovf(l)
          r = a - b
        else:
          if a != 0 and b != 0:
            if (a == -1 and b == low(int64)) or (b == -1 and a == low(int64)): ovf(l)
            let p = a *% b
            if p div b != a: ovf(l)
            r = p
        return r
      let r = (case op
               of opAdd: a + b
               of opSub: a - b
               else: a * b)
      if r < intMin(t) or r > intMax(t): ovf(l)
      return r
    of opDiv, opMod:
      if b == 0: panic("division by zero", l)
      if a == intMin(t) and b == -1: ovf(l)
      return (if op == opDiv: a div b else: a mod b)
    of opShl:
      if b < 0 or b >= int64(t.bits): panic("shift count out of range", l)
      if a < 0: panic("left shift of a negative value", l)
      if a > (intMax(t) shr b): ovf(l)
      return wrapInt(a shl b, t)
    of opShr:
      if b < 0 or b >= int64(t.bits): panic("shift count out of range", l)
      return a shr b
    else: raise newException(ValueError, "interpreter: bad signed op")
  let ua = cast[uint64](a)
  let ub = cast[uint64](b)
  case op
  of opAdd: wrapInt(a +% b, t)
  of opSub: wrapInt(a -% b, t)
  of opMul: wrapInt(a *% b, t)
  of opDiv:
    if ub == 0: panic("division by zero", l)
    wrapInt(cast[int64](ua div ub), t)
  of opMod:
    if ub == 0: panic("division by zero", l)
    wrapInt(cast[int64](ua mod ub), t)
  of opShl:
    if b < 0 or b >= int64(t.bits): panic("shift count out of range", l)
    wrapInt(cast[int64](ua shl uint64(b)), t)
  of opShr:
    if b < 0 or b >= int64(t.bits): panic("shift count out of range", l)
    wrapInt(cast[int64](ua shr uint64(b)), t)
  else: raise newException(ValueError, "interpreter: bad unsigned op")

proc cmpInts(op: Op, a, b: int64, t: Ty): bool =
  let unsigned = t.kind == tyInt and not t.signed
  case op
  of opEq: a == b
  of opNe: a != b
  of opLt: (if unsigned: cast[uint64](a) < cast[uint64](b) else: a < b)
  of opLe: (if unsigned: cast[uint64](a) <= cast[uint64](b) else: a <= b)
  of opGt: (if unsigned: cast[uint64](a) > cast[uint64](b) else: a > b)
  else: (if unsigned: cast[uint64](a) >= cast[uint64](b) else: a >= b)

proc fl(x: float64, t: Ty): float64 = (if t.bits == 32: float64(float32(x)) else: x)

proc sameVal(a, b: Val): bool =
  if a.k != b.k: return false
  case a.k
  of vkInt: a.i == b.i
  of vkFloat: a.f == b.f
  of vkStr: a.s == b.s
  of vkObj: a.o == b.o
  of vkArr: a.a == b.a
  of vkClo: a.c == b.c
  of vkAgg: a.g == b.g
  of vkPtr: a.p == b.p and a.off == b.off and a.raw == b.raw
  of vkFn: a.fn == b.fn

# ------------------------------------------------------------------ hashing (as rt.h)

proc hashU64(x0: uint64): uint64 =
  var x = x0
  x = x xor (x shr 30); x = x * 0xbf58476d1ce4e5b9'u64
  x = x xor (x shr 27); x = x * 0x94d049bb133111eb'u64
  x xor (x shr 31)

proc hashStr(s: string): uint64 =
  var h = 1469598103934665603'u64
  for ch in s:
    h = h xor uint64(ord(ch))
    h = h * 1099511628211'u64
  h

# ------------------------------------------------------------------ sizes (C layout, for sizeof)

proc alignOf(t: Ty): int
proc sizeOf(t: Ty): int =
  case t.kind
  of tyVoid: 1
  of tyBool: 1
  of tyInt: (if t.sizeT: 8 else: t.bits div 8)
  of tyFloat: t.bits div 8
  of tyStr: 24
  of tyStruct:
    var off = 0
    var al = 1
    for f in t.fields:
      let a = alignOf(f.ty)
      al = max(al, a)
      off = (off + a - 1) div a * a + sizeOf(f.ty)
    (off + al - 1) div al * al
  of tyEnum:
    if isPlainEnum(t): 4
    else:
      var big = 0
      var al = 4
      for v in t.variants:
        var off = 0
        for f in v.fields:
          let a = alignOf(f.ty)
          al = max(al, a)
          off = (off + a - 1) div a * a + sizeOf(f.ty)
        big = max(big, off)
      (4 + al - 1) div al * al + (big + al - 1) div al * al
  else: 8

proc alignOf(t: Ty): int =
  case t.kind
  of tyStruct:
    result = 1
    for f in t.fields: result = max(result, alignOf(f.ty))
  of tyEnum: result = (if isPlainEnum(t): 4 else: 8)
  of tyStr: result = 8
  else: result = min(sizeOf(t), 8)

# ------------------------------------------------------------------ evaluation

proc eval(f: Frame, e: IExpr): Val
proc place(f: Frame, e: IExpr): tuple[c: Cells, i: int]
proc rawPlace(a: uint, t: Ty, l: Loc): tuple[c: Cells, i: int]
proc fieldOff(t: Ty, idx: int): int
proc execBody(f: Frame, body: seq[IStmt]): Flow
proc dbgStep(f: Frame, s: IStmt)

proc lookup(f: Frame, name: string): int =
  var k = f.names.len - 1
  while k >= 0:
    if f.names[k].n == name: return f.names[k].i
    dec k
  raise newException(ValueError, "interpreter: unknown variable " & name)

proc declare(f: Frame, name: string, v: Val, ty: Ty = nil) =
  f.names.add (name, f.cells.d.len, ty)
  f.cells.d.add v

proc asObj(v: Val, l: Loc): Obj =
  if v.o == nil: panic("null reference", l)
  v.o

proc tempCells(v: Val): tuple[c: Cells, i: int] = (Cells(d: @[v]), 0)

proc place(f: Frame, e: IExpr): tuple[c: Cells, i: int] =
  case e.kind
  of ieVar: (f.cells, lookup(f, e.sval))
  of ieField:
    let b = e.args[0]
    if b.ty.kind == tyClass:
      let o = asObj(eval(f, b), e.loc)
      (o.cells, fieldIndex(b.ty, e.sval))
    elif b.kind in {ieVar, ieField, ieDeref, ieIndex, ieArrAt, ieEnvField}:
      let pl = place(f, b)
      if pl.c.rawTy != nil:              # a field of a struct in C memory: its own place there, written through
        rawPlace(pl.c.rawAddr + uint(fieldOff(b.ty, structIndex(b.ty, e.sval))), e.ty, e.loc)
      else: (pl.c.d[pl.i].g, structIndex(b.ty, e.sval))
    else:
      (eval(f, b).g, structIndex(b.ty, e.sval))
  of ieDeref:
    let p = eval(f, e.args[0])
    if p.p == nil: rawPlace(p.raw, e.ty, e.loc)
    else: (p.p, p.off)
  of ieIndex:
    let p = eval(f, e.args[0])
    let n = eval(f, e.args[1]).i
    if p.p == nil: rawPlace(p.raw + uint(n * int64(sizeOf(e.ty))), e.ty, e.loc)
    else: (p.p, p.off + int(n))
  of ieArrAt:
    let a = eval(f, e.args[0])
    if a.a == nil: panic("null reference", e.loc)
    let i = eval(f, e.args[1]).i
    if i < 0 or uint64(i) >= uint64(a.a.cells.d.len): panic("index out of bounds", e.loc)
    (a.a.cells, int(i))
  of ieEnvField:
    let env = f.cells.d[lookup(f, "tx_env")].c
    (Cells(d: env.caps), parseInt(e.sval))
  else:
    tempCells(eval(f, e))

proc load(pl: tuple[c: Cells, i: int], l: Loc): Val =
  if pl.i < 0 or pl.i >= pl.c.d.len: panic("invalid memory access", l)
  copyVal(pl.c.d[pl.i])

proc writeRawSimple(a: uint, t: Ty, v: Val, l: Loc)

proc store(pl: tuple[c: Cells, i: int], v: Val, l: Loc) =
  if pl.i < 0 or pl.i >= pl.c.d.len: panic("invalid memory access", l)
  if pl.c.ro: unsupported("writing a field of a struct that lives in C memory", l)
  if pl.c.rawTy != nil: writeRawSimple(pl.c.rawAddr, pl.c.rawTy, v, l)
  pl.c.d[pl.i] = v

proc newObj(cls: Ty, vals: seq[Val]): Val =
  inc S.live
  Val(k: vkObj, o: Obj(rc: 1, weak: 0, cls: cls, cells: Cells(d: vals)))

proc newArr(vals: seq[Val]): Val =
  inc S.live
  Val(k: vkArr, a: Arr(rc: 1, cells: Cells(d: vals, homog: true)))

proc dispatch(e: IExpr, recv: Val): IFunc =
  ## The version of a method that the receiver's own class runs
  if recv.k == vkObj and recv.o != nil:
    var cur = recv.o.cls
    while not cur.isNil:
      let nm = cur.sname & "__" & e.vname
      if nm in S.funcs and not S.funcs[nm].abstract: return S.funcs[nm]
      cur = cur.super
  S.funcs[e.sval]

proc evalArgs(f: Frame, es: seq[IExpr]): seq[Val] =
  for a in es: result.add eval(f, a)

proc castVal(f: Frame, e: IExpr): Val =
  let a = e.args[0]
  let v = eval(f, a)
  let src = a.ty
  let dst = e.ty
  case dst.kind
  of tyInt:
    case src.kind
    of tyFloat: vi(f2i(v.f, dst, e.loc))
    of tyInt, tyBool, tyEnum: vi(wrapInt(v.i, dst))
    else: v
  of tyFloat:
    case src.kind
    of tyFloat: vf(fl(v.f, dst))
    of tyInt:
      if not src.signed and src.bits == 64: vf(fl(float64(cast[uint64](v.i)), dst))
      else: vf(fl(float64(v.i), dst))
    else: v
  of tyBool: vi(if v.k == vkInt: (if v.i != 0: 1 else: 0) else: 1)
  of tyPtr:
    if v.p != nil and src.kind == tyPtr and src.elem.kind != dst.elem.kind and src.elem.kind != tyVoid and dst.elem.kind != tyVoid:
      unsupported("reinterpreting memory as another type", e.loc)
    v
  else: v

proc evalBin(f: Frame, e: IExpr): Val =
  let t = e.args[0].ty
  case e.op
  of opLAnd:
    if eval(f, e.args[0]).i == 0: return vi(0)
    return vb(eval(f, e.args[1]).i != 0)
  of opLOr:
    if eval(f, e.args[0]).i != 0: return vi(1)
    return vb(eval(f, e.args[1]).i != 0)
  else: discard
  let a = eval(f, e.args[0])
  let b = eval(f, e.args[1])
  case e.op
  of opEq, opNe, opLt, opLe, opGt, opGe:
    if a.k == vkFloat:
      return vb(case e.op
                of opEq: a.f == b.f
                of opNe: a.f != b.f
                of opLt: a.f < b.f
                of opLe: a.f <= b.f
                of opGt: a.f > b.f
                else: a.f >= b.f)
    if a.k == vkInt: return vb(cmpInts(e.op, a.i, b.i, t))
    let same = sameVal(a, b)
    if e.op == opEq: return vb(same)
    if e.op == opNe: return vb(not same)
    unsupported("ordering comparison of " & t.name, e.loc)
  else: discard
  if t.kind == tyFloat:
    return vf(fl(case e.op
                 of opAdd: a.f + b.f
                 of opSub: a.f - b.f
                 of opMul: a.f * b.f
                 else: a.f / b.f, t))
  case e.op
  of opAdd, opSub, opMul, opDiv, opMod, opShl, opShr: vi(arithInt(e.op, a.i, b.i, t, e.loc))
  of opWAdd: vi(wrapInt(a.i +% b.i, t))
  of opWSub: vi(wrapInt(a.i -% b.i, t))
  of opWMul: vi(wrapInt(a.i *% b.i, t))
  of opSAdd, opSSub, opSMul: vi(satInt(e.op, a.i, b.i, t))
  of opAnd: vi(wrapInt(a.i and b.i, t))
  of opOr: vi(wrapInt(a.i or b.i, t))
  of opXor: vi(wrapInt(a.i xor b.i, t))
  of opEq, opNe, opLt, opLe, opGt, opGe, opLAnd, opLOr: vi(0)   # handled above


# ------------------------------------------------------------------ C memory and calls (libffi)

proc intSize(t: Ty): int = (if t.sizeT: 8 else: max(t.bits div 8, 1))

proc fieldOff(t: Ty, idx: int): int =
  ## Byte offset of field `idx` of a struct, with C's layout (the same rule as sizeOf).
  var off = 0
  for k, f in t.fields:
    let a = alignOf(f.ty)
    off = (off + a - 1) div a * a
    if k == idx: return off
    off += sizeOf(f.ty)
  off

proc at(mem: pointer, n: int): pointer = cast[pointer](cast[uint](mem) + uint(n))

type Pinned = object
  ## A buffer of C memory holding a copy of interpreter cells, for the length of one call.
  cells: Cells
  off, n: int
  ty: Ty
  mem: pointer

var cstrCache: Table[string, uint]
proc cstrOf(s: string): uint =
  ## A NUL-terminated copy of `s` that stays valid for the whole run (one per distinct text).
  if s in cstrCache: return cstrCache[s]
  let m = alloc0(s.len + 1)
  if s.len > 0: copyMem(m, unsafeAddr s[0], s.len)
  cstrCache[s] = cast[uint](m)
  cast[uint](m)

proc rawPtr(a: uint): Val = Val(k: vkPtr, p: nil, off: 0, raw: a)

proc readRaw(mem: pointer, t: Ty): Val
proc writeRaw(mem: pointer, t: Ty, v: Val, pins: var seq[Pinned], l: Loc)
proc callbackFor(name: string, t: Ty, l: Loc): pointer

proc readInt(mem: pointer, size: int, signed: bool): int64 =
  var u: uint64
  copyMem(addr u, mem, size)
  if signed and size < 8:
    let sh = 64 - size * 8
    cast[int64](u shl sh) shr sh
  else: cast[int64](u)

proc readRaw(mem: pointer, t: Ty): Val =
  case t.kind
  of tyInt: vi(readInt(mem, intSize(t), t.signed))
  of tyBool: vi(if cast[ptr uint8](mem)[] != 0: 1 else: 0)
  of tyFloat:
    if t.bits == 32: vf(float64(cast[ptr float32](mem)[])) else: vf(cast[ptr float64](mem)[])
  of tyPtr: rawPtr(cast[ptr uint](mem)[])
  of tyEnum:
    if isPlainEnum(t): vi(readInt(mem, 4, true))
    else: raise newException(TxUnsupported, "interpreter: reading an enum with payloads from C memory")
  of tyStruct:
    let c = Cells()
    for k, f in t.fields: c.d.add readRaw(at(mem, fieldOff(t, k)), f.ty)
    Val(k: vkAgg, g: c)
  of tyVoid: vi(0)
  else: raise newException(TxUnsupported, "interpreter: reading a " & t.name & " from C memory")

proc markRo(v: Val) =
  if v.k == vkAgg:
    v.g.ro = true
    for x in v.g.d: markRo(x)

# Memory from `alloc` is real C memory (calloc), so pointers into it can be cast to other types, handed to C, and kept by it.
# The interpreter remembers each block, with a guard area after it, so a bad access aborts like the compiled program does under
# the sanitizers instead of corrupting the interpreter.
type Block = object
  base: uint
  size: int
  freed: bool
const guard = 16
var blocks: seq[Block]            ## sorted by base; freed blocks stay (as tombstones) to catch use after free
var liveBlocks = 0

proc c_calloc(n, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}
proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}

proc blockAt(a: uint): int =
  ## index of the last block whose base is <= a, or -1
  var lo = 0
  var hi = blocks.high
  result = -1
  while lo <= hi:
    let mid = (lo + hi) div 2
    if blocks[mid].base <= a:
      result = mid
      lo = mid + 1
    else: hi = mid - 1

proc checkAccess(a: uint, len: int, l: Loc) =
  let i = blockAt(a)
  if i < 0: return                   # not ours (memory from C): unchecked
  let b = blocks[i]
  if a >= b.base + uint(b.size) + guard: return
  if b.freed: panic("invalid memory access (use after free)", l)
  if a + uint(len) > b.base + uint(b.size): panic("invalid memory access (out of bounds)", l)

proc allocBlock(bytes: int): uint =
  let m = c_calloc(csize_t(bytes + guard), 1)
  if m == nil: raise newException(TxPanic, "out of memory")
  let a = cast[uint](m)
  var i = blockAt(a)
  if i >= 0 and blocks[i].base == a: blocks[i] = Block(base: a, size: bytes)      # reuses a freed block's address
  else:
    blocks.insert(Block(base: a, size: bytes), i + 1)
  inc liveBlocks
  a

proc freeBlock(a: uint, l: Loc) =
  if a == 0: return
  let i = blockAt(a)
  if i >= 0 and blocks[i].base == a:
    if blocks[i].freed: panic("invalid free (double free)", l)
    blocks[i].freed = true
    dec liveBlocks
    c_free(cast[pointer](a))
  elif i >= 0 and a < blocks[i].base + uint(blocks[i].size) + guard and not blocks[i].freed:
    panic("invalid free (the pointer is not the start of the block)", l)
  else: c_free(cast[pointer](a))      # memory from C: its own allocator

proc rawPlace(a: uint, t: Ty, l: Loc): tuple[c: Cells, i: int] =
  ## An element of C memory as a one-cell place: reading it reads C, storing writes through (see `store`).
  if a == 0: panic("invalid memory access (NULL pointer)", l)
  checkAccess(a, max(sizeOf(t), 1), l)
  let v = readRaw(cast[pointer](a), t)
  markRo(v)
  (Cells(d: @[v], rawAddr: a, rawTy: t), 0)

proc pinPtr(v: Val, elem: Ty, pins: var seq[Pinned], l: Loc): pointer =
  ## The C address to hand over for pointer value `v` that points at `elem`s.
  if v.p == nil: return cast[pointer](v.raw)
  if elem == nil or elem.kind == tyVoid:
    unsupported("passing a pointer to interpreter memory whose type is unknown (cast it to a typed pointer first)", l)
  let n = if v.p.homog: max(v.p.d.len - v.off, 0) else: 1
  let sz = max(sizeOf(elem), 1)
  let mem = alloc0(sz * max(n, 1) + 8)
  pins.add Pinned(cells: v.p, off: v.off, n: n, ty: elem, mem: mem)
  for i in 0 ..< n:
    if v.off + i < v.p.d.len: writeRaw(at(mem, i * sz), elem, v.p.d[v.off + i], pins, l)
  mem

proc writeRaw(mem: pointer, t: Ty, v: Val, pins: var seq[Pinned], l: Loc) =
  case t.kind
  of tyInt:
    var x = v.i
    copyMem(mem, addr x, intSize(t))
  of tyBool:
    cast[ptr uint8](mem)[] = (if v.i != 0: 1'u8 else: 0'u8)
  of tyFloat:
    if t.bits == 32: cast[ptr float32](mem)[] = float32(v.f) else: cast[ptr float64](mem)[] = v.f
  of tyPtr:
    cast[ptr pointer](mem)[] = pinPtr(v, t.elem, pins, l)
  of tyFn:
    cast[ptr pointer](mem)[] = (if v.fn == "": nil else: callbackFor(v.fn, t, l))
  of tyEnum:
    if not isPlainEnum(t): unsupported("passing an enum with payloads to C", l)
    var x = v.i
    copyMem(mem, addr x, 4)
  of tyStruct:
    for k, f in t.fields: writeRaw(at(mem, fieldOff(t, k)), f.ty, v.g.d[k], pins, l)
  else: unsupported("passing a " & t.name & " to C", l)

proc readBack(old: Val, mem: pointer, t: Ty): Val =
  ## The value C left in `mem`, in place of `old` (a struct is updated where it is, a pointer to
  ## interpreter memory stays one).
  case t.kind
  of tyStruct:
    if old.k == vkAgg:
      for k, f in t.fields: old.g.d[k] = readBack(old.g.d[k], at(mem, fieldOff(t, k)), f.ty)
      old
    else: readRaw(mem, t)
  of tyPtr:
    if old.k == vkPtr and old.p != nil: old else: readRaw(mem, t)
  of tyFn: old
  else: readRaw(mem, t)

proc unpin(pins: seq[Pinned]) =
  for p in pins:
    let sz = max(sizeOf(p.ty), 1)
    for i in 0 ..< p.n:
      if p.off + i < p.cells.d.len:
        p.cells.d[p.off + i] = readBack(p.cells.d[p.off + i], at(p.mem, i * sz), p.ty)
    dealloc(p.mem)

var ffiTypes: Table[pointer, ptr FfiType]
proc ffiOf(t: Ty): ptr FfiType =
  case t.kind
  of tyVoid: addr ffiVoid
  of tyBool: addr ffiUint8
  of tyInt:
    case intSize(t)
    of 1: (if t.signed: addr ffiSint8 else: addr ffiUint8)
    of 2: (if t.signed: addr ffiSint16 else: addr ffiUint16)
    of 4: (if t.signed: addr ffiSint32 else: addr ffiUint32)
    else: (if t.signed: addr ffiSint64 else: addr ffiUint64)
  of tyFloat: (if t.bits == 32: addr ffiFloat else: addr ffiDouble)
  of tyEnum: addr ffiSint32
  of tyStruct:
    let key = cast[pointer](t)
    if key in ffiTypes: return ffiTypes[key]
    let r = cast[ptr FfiType](alloc0(sizeof(FfiType)))
    r.kind = cushort(ffiStruct)
    let els = cast[ptr UncheckedArray[ptr FfiType]](alloc0(sizeof(pointer) * (t.fields.len + 1)))
    for k, f in t.fields: els[k] = ffiOf(f.ty)
    r.elements = els
    ffiTypes[key] = r
    r
  else: addr ffiPointer

type CbRec = object
  fn: string
  ty: Ty
  loc: Loc
var cbs: seq[CbRec]
var cbCache: Table[string, pointer]

proc trampoline(cif: ptr FfiCif, ret: pointer, args: ptr UncheckedArray[pointer], user: pointer) {.cdecl.} =
  ## C calls a texel function: read the arguments out of C's registers, run it, write the result back.
  let rec = cbs[cast[int](user) - 1]
  var vals: seq[Val]
  for i, pt in rec.ty.params: vals.add readRaw(args[i], pt)
  let r = callFn(S.funcs[rec.fn], vals)
  let rt = rec.ty.ret
  case rt.kind
  of tyVoid: discard
  of tyInt, tyBool, tyEnum:      # libffi wants integers widened to a full word
    var w = r.i
    copyMem(ret, addr w, 8)
  else:
    var pins: seq[Pinned]
    writeRaw(ret, rt, r, pins, rec.loc)

proc callbackFor(name: string, t: Ty, l: Loc): pointer =
  let key = name & "/" & t.name
  if key in cbCache: return cbCache[key]
  if name notin S.funcs: unsupported("passing the function " & name & " to C", l)
  cbs.add CbRec(fn: name, ty: t, loc: l)
  var ats: seq[ptr FfiType]
  for p in t.params: ats.add ffiOf(p)
  let code = makeCallback(ffiOf(t.ret), ats, trampoline, cast[pointer](cbs.len))
  if code == nil: unsupported("libffi could not make a callback for " & name, l)
  cbCache[key] = code
  code

proc pointee(e: IExpr): Ty =
  ## What an argument pointer points at, looking through `as c.void*` casts.
  var x = e
  while x.ty.kind == tyPtr and x.ty.elem.kind == tyVoid and x.kind == ieCast and x.args[0].ty.kind == tyPtr:
    x = x.args[0]
  if x.ty.kind != tyPtr: nil
  elif x.ty.elem.kind == tyVoid: x.ty.origin
  else: x.ty.elem

proc ffiCall(e: IExpr, a: seq[Val]): Val =
  let fnp = findSymbol(e.sval)
  if fnp == nil:
    unsupported("the C function " & e.sval & " has no symbol in the libraries loaded (a macro or a `static inline` function, or a " &
                "library missing from -l); compiled programs get it from the header", e.loc)
  let nfixed = int(e.ival)
  var pins: seq[Pinned]
  var types: seq[ptr FfiType]
  var bufs: seq[pointer]
  var frees: seq[pointer]
  for i, arg in e.args:
    let t = arg.ty
    let mem = alloc0(max(sizeOf(t), 8))
    frees.add mem
    if t.kind == tyPtr: cast[ptr pointer](mem)[] = pinPtr(a[i], pointee(arg), pins, e.loc)
    else: writeRaw(mem, t, a[i], pins, e.loc)
    types.add (if t.kind == tyBool and nfixed >= 0 and i >= nfixed: addr ffiSint32 else: ffiOf(t))
    bufs.add mem
  let rt = e.ty
  let ret = alloc0(max(sizeOf(rt), 16))
  frees.add ret
  let ok = callC(fnp, ffiOf(rt), types, bufs, nfixed, ret)
  result = (if ok: readRaw(ret, rt) else: vi(0))
  unpin(pins)
  for m in frees: dealloc(m)
  if not ok: unsupported("libffi cannot call " & e.sval & " with this signature", e.loc)

proc writeRawSimple(a: uint, t: Ty, v: Val, l: Loc) =
  var pins: seq[Pinned]
  writeRaw(cast[pointer](a), t, v, pins, l)
  if pins.len > 0: unsupported("storing a pointer to interpreter memory into C memory", l)

proc nativeCall(e: IExpr, a: seq[Val]): Val =
  ## The few C library functions the interpreter provides itself, until it can call any C function
  ## (libffi). The standard library's `std/math` is what needs them.
  case e.sval
  of "sqrt": vf(sqrt(a[0].f))
  of "pow": vf(pow(a[0].f, a[1].f))
  of "sin": vf(sin(a[0].f))
  of "cos": vf(cos(a[0].f))
  of "tan": vf(tan(a[0].f))
  of "asin": vf(arcsin(a[0].f))
  of "acos": vf(arccos(a[0].f))
  of "atan": vf(arctan(a[0].f))
  of "atan2": vf(arctan2(a[0].f, a[1].f))
  of "exp": vf(exp(a[0].f))
  of "log": vf(ln(a[0].f))
  of "log10": vf(log10(a[0].f))
  of "floor": vf(floor(a[0].f))
  of "ceil": vf(ceil(a[0].f))
  of "round": vf(round(a[0].f))
  of "trunc": vf(trunc(a[0].f))
  of "fabs": vf(abs(a[0].f))
  of "fmod": vf(a[0].f mod a[1].f)
  of "fflush": (if S.capture: discard else: stdout.flushFile); vi(0)
  else: ffiCall(e, a)

proc evalBuiltin(f: Frame, e: IExpr): Val =
  case e.builtin
  of bWriteStr: putStr(eval(f, e.args[0]).s); vi(0)
  of bWriteInt: putStr($eval(f, e.args[0]).i); vi(0)
  of bWriteUint: putStr($cast[uint64](eval(f, e.args[0]).i)); vi(0)
  of bWriteFloat: putStr(cFormat(int(e.ival), eval(f, e.args[0]).f)); vi(0)
  of bWriteBool: putStr(if eval(f, e.args[0]).i != 0: "true" else: "false"); vi(0)
  of bNewline: putStr("\n"); vi(0)
  of bStrEq: vb(eval(f, e.args[0]).s == eval(f, e.args[1]).s)
  of bStrLen: vi(eval(f, e.args[0]).s.len)
  of bStrAt:
    let s = eval(f, e.args[0]).s
    let i = eval(f, e.args[1]).i
    if i < 0 or uint64(i) >= uint64(s.len): panic("index out of bounds", e.loc)
    vi(int64(ord(s[int(i)])))
  of bStrCat:
    let a = eval(f, e.args[0]).s
    let b = eval(f, e.args[1]).s
    vs(a & b)
  of bArrLen:
    let a = eval(f, e.args[0])
    vi(if a.a == nil: 0 else: a.a.cells.d.len)
  of bArrPtr:
    let a = eval(f, e.args[0])
    if a.a == nil or a.a.cells.d.len == 0: Val(k: vkPtr, p: nil, off: 0)
    else: Val(k: vkPtr, p: a.a.cells, off: 0)
  of bStrCStr: rawPtr(cstrOf(eval(f, e.args[0]).s))
  of bArgCount: vi(S.args.len)
  of bArg:
    let i = eval(f, e.args[0]).i
    if i < 0 or i >= int64(S.args.len): panic("argument number out of range", e.loc)
    vs(S.args[int(i)])
  of bHash:
    let v = eval(f, e.args[0])
    vi(cast[int64](if v.k == vkStr: hashStr(v.s) else: hashU64(cast[uint64](v.i))))
  of bPanic:
    if e.args.len > 0: panic(eval(f, e.args[0]).s, e.loc)
    panic(e.sval, e.loc)
  of bWeakNew:
    let v = eval(f, e.args[0])
    if v.o != nil: inc v.o.weak
    v
  of bWeakGet:
    let v = eval(f, e.args[0])
    if v.o == nil or v.o.rc == 0: nullObj()
    else:
      inc v.o.rc
      v
  of bArrPush:
    let a = eval(f, e.args[0])
    let v = eval(f, e.args[1])
    if a.a == nil: panic("null reference", e.loc)
    a.a.cells.d.add v
    vi(0)
  of bArrPop:
    let a = eval(f, e.args[0])
    if a.a == nil or a.a.cells.d.len == 0: panic("pop from an empty array", e.loc)
    a.a.cells.d.pop()
  of bAlloc:
    let n = cast[uint64](eval(f, e.args[0]).i)
    let sz = uint64(max(sizeOf(e.tyArg), 1))
    if n > 1'u64 shl 31 or (n != 0 and sz > (1'u64 shl 40) div n): panic("out of memory", e.loc)
    rawPtr(allocBlock(int(n * sz)))
  of bFree:
    let p = eval(f, e.args[0])
    if p.p != nil: panic("invalid free (not memory from alloc)", e.loc)
    freeBlock(p.raw, e.loc)
    vi(0)

proc eval(f: Frame, e: IExpr): Val =
  case e.kind
  of ieNone: vi(0)
  of ieInt: vi(e.ival)
  of ieFloat: vf(fl(e.fval, e.ty))
  of ieBool: vi(e.ival)
  of ieStr: vs(e.sval)
  of ieVar, ieField, ieDeref, ieIndex, ieArrAt, ieEnvField: load(place(f, e), e.loc)
  of ieUnary:
    let a = eval(f, e.args[0])
    case e.uop
    of uoNot: vb(a.i == 0)
    of uoBitNot: vi(wrapInt(not a.i, e.ty))
    of uoNeg:
      if e.ty.kind == tyFloat: vf(-a.f)
      elif e.ty.signed:
        if a.i == intMin(e.ty): ovf(e.loc)
        vi(-a.i)
      else: vi(wrapInt(0 -% a.i, e.ty))
  of ieBinary: evalBin(f, e)
  of ieCast: castVal(f, e)
  of ieCall:
    let args = evalArgs(f, e.args)
    var fn = S.funcs[e.sval]
    if e.vcls.len > 0: fn = dispatch(e, args[0])
    callFn(fn, args)
  of ieBuiltin: evalBuiltin(f, e)
  of ieSelect:
    if eval(f, e.args[0]).i != 0: eval(f, e.args[1]) else: eval(f, e.args[2])
  of ieInterp:
    S.sinks.add ""
    for a in e.args: discard eval(f, a)
    vs(S.sinks.pop())
  of ieArrayLit: newArr(evalArgs(f, e.args))
  of ieVariantNew:
    if isPlainEnum(e.ty): vi(e.ival)
    else:
      let c = Cells(d: @[vi(e.ival)])
      for a in e.args: c.d.add eval(f, a)
      Val(k: vkAgg, g: c)
  of ieTagOf:
    let v = eval(f, e.args[0])
    if isPlainEnum(e.args[0].ty): vi(v.i) else: vi(v.g.d[0].i)
  of ieVarField:
    let v = eval(f, e.args[0])
    copyVal(v.g.d[variantField(e.args[0].ty, int(e.ival), e.sval)])
  of ieClosure:
    inc S.live
    Val(k: vkClo, c: Clo(rc: 1, id: int(e.ival), caps: evalArgs(f, e.args)))
  of ieCallClosure:
    let clo = eval(f, e.args[0])
    if clo.c == nil: panic("null reference", e.loc)
    var args = @[clo]
    for a in e.args[1 .. ^1]: args.add eval(f, a)
    callFn(S.funcs[S.prog.closures[clo.c.id - 1].lambda], args)
  of ieStructLit:
    let c = Cells()
    for k, fld in e.ty.fields:
      if k < e.args.len and not e.args[k].isNil: c.d.add eval(f, e.args[k])
      else: c.d.add zeroOf(fld.ty)
    Val(k: vkAgg, g: c)
  of ieAddr:
    let pl = place(f, e.args[0])
    if pl.c.rawTy != nil: rawPtr(pl.c.rawAddr)
    else: Val(k: vkPtr, p: pl.c, off: pl.i)
  of ieNull: zeroOf(e.ty)
  of ieSizeof: vi(sizeOf(e.tyArg))
  of ieFnRef: Val(k: vkFn, fn: e.sval)
  of ieCallPtr:
    let fp = eval(f, e.args[0])
    if fp.fn == "" or fp.fn notin S.funcs: panic("call through an invalid function pointer", e.loc)
    callFn(S.funcs[fp.fn], evalArgs(f, e.args[1 .. ^1]))
  of ieRetain:
    let v = eval(f, e.args[0])
    retain(e.args[0].ty, v)
    v
  of ieNew:
    newObj(plainClass(e.ty), evalArgs(f, e.args))
  of ieNullCheck:
    let v = eval(f, e.args[0])
    if v.o == nil: panic("null reference", e.loc)
    v
  of ieBox:
    Val(k: vkPtr, p: Cells(d: @[eval(f, e.args[0])]), off: 0)
  of ieTake:
    let pl = place(f, e.args[0])
    let v = pl.c.d[pl.i]
    pl.c.d[pl.i] = zeroOf(e.ty)
    v
  of ieIsA:
    let v = eval(f, e.args[0])
    vb(v.o != nil and isSubclass(v.o.cls, e.tyArg))
  of ieDowncast:
    let v = eval(f, e.args[0])
    if v.o != nil and isSubclass(v.o.cls, e.tyArg): v
    elif e.ty.nullable: nullObj()
    elif v.o == nil: panic("null reference", e.loc)
    else: panic("this object is not a " & e.tyArg.sname, e.loc)
  of ieCCall: nativeCall(e, evalArgs(f, e.args))
  of ieCStr: rawPtr(cstrOf(e.sval))
  of ieCVar:
    let p = findSymbol(e.sval)
    if p == nil: unsupported("the C variable " & e.sval & " has no symbol in the libraries loaded", e.loc)
    readRaw(p, e.ty)

# ------------------------------------------------------------------ statements

proc scoped(f: Frame, body: seq[IStmt]): Flow =
  let nm = f.names.len
  let nc = f.cells.d.len
  result = execBody(f, body)
  f.names.setLen(nm)
  f.cells.d.setLen(nc)

proc exec(f: Frame, s: IStmt): Flow =
  if S.dbg != nil: dbgStep(f, s)
  case s.kind
  of isVar:
    if s.a.isNil: declare(f, s.name, zeroOf(s.ty), s.ty)
    else: declare(f, s.name, eval(f, s.a), s.ty)
    fNext
  of isAssign:
    let v = eval(f, s.b)
    store(place(f, s.a), v, s.loc)
    fNext
  of isIf:
    if eval(f, s.a).i != 0: scoped(f, s.body) else: scoped(f, s.els)
  of isWhile:
    while eval(f, s.a).i != 0:
      if S.dbg != nil: f.line = 0           # each pass through the body is a new line for the debugger
      case scoped(f, s.body)
      of fBreak: break
      of fRet: return fRet
      of fNext, fCont: discard
    fNext
  of isForRange:
    let lo = eval(f, s.a).i
    let hi = eval(f, s.b).i
    let t = s.ty
    let nm = f.names.len
    let nc = f.cells.d.len
    declare(f, s.name, vi(lo), s.ty)
    let slot = f.cells.d.len - 1
    var done = (if s.inclusive: cmpInts(opGt, lo, hi, t) else: not cmpInts(opLt, lo, hi, t))
    var cur = lo
    var outFlow = fNext
    while not done:
      f.cells.d[slot] = vi(cur)
      if S.dbg != nil: f.line = 0
      case scoped(f, s.body)
      of fBreak: break
      of fRet:
        outFlow = fRet
        break
      of fNext, fCont: discard
      cur = f.cells.d[slot].i
      if s.inclusive:
        done = cur == hi
        if not done: cur = wrapInt(cur + 1, t)
      else:
        cur = wrapInt(cur + 1, t)
        done = not cmpInts(opLt, cur, hi, t)
    f.names.setLen(nm)
    f.cells.d.setLen(nc)
    outFlow
  of isBreak: fBreak
  of isContinue: fCont
  of isReturn:
    if not s.a.isNil: f.ret = eval(f, s.a)
    fRet
  of isExpr:
    discard eval(f, s.a)
    fNext
  of isRelease:
    release(s.a.ty, eval(f, s.a))
    fNext
  of isBlock: scoped(f, s.body)

proc execBody(f: Frame, body: seq[IStmt]): Flow =
  for s in body:
    let fl = exec(f, s)
    if fl != fNext: return fl
  fNext

proc callFn(fn: IFunc, args: seq[Val]): Val =
  if fn.abstract: raise newException(ValueError, "interpreter: call of an interface method " & fn.name)
  inc S.depth
  if S.depth > 5000: panicAt("stack overflow (the interpreter allows 5000 nested calls)", locText(fn.loc))
  let f = Frame(cells: Cells(d: args), fnName: fn.name, file: fn.loc.file, line: 0)
  for i, p in fn.params: f.names.add (p.name, i, p.ty)
  f.ret = zeroOf(fn.ret)
  S.stack.add f
  if S.dbg != nil and fn.name in S.dbg.fnBreaks: S.dbg.stopNext = true
  discard execBody(f, fn.body)
  S.stack.setLen(S.stack.len - 1)
  dec S.depth
  f.ret

# ------------------------------------------------------------------ entry points

proc newSession*(prog: IProgram, args: seq[string]): Session =
  result = Session(prog: prog, args: args)
  for fn in prog.funcs: result.funcs[fn.name] = fn
  for c in prog.structs:
    if c.kind == tyClass: result.classes[c.sname] = c

proc flushOut() =
  if S.capture: return
  stdout.flushFile

# ------------------------------------------------------------------ debugging

proc sameFile(a, b: string): bool = extractFilename(a) == extractFilename(b)

proc dbgStop(why: string) =
  let d = S.dbg
  if d.inStop: return                # a `print` evaluated at a stop must not stop again
  d.inStop = true
  d.sel = 0
  d.stopNext = false
  flushOut()
  let go = d.onStop(why)
  d.inStop = false
  if not go:
    d.quit = true
    raise (ref TxQuit)(msg: "quit")

proc dbgStep(f: Frame, s: IStmt) =
  let d = S.dbg
  if d.inStop or s.loc.line == 0: return
  # one stop per line and call: several statements on a line (or a loop on one line) do not stop each time
  let fresh = not (f.line == s.loc.line and f.file == s.loc.file)
  f.file = s.loc.file
  f.line = s.loc.line
  if not fresh and not d.stopNext: return
  var why = ""
  if d.stopNext: why = "function breakpoint"
  else:
    for b in d.breaks:
      if b.line == s.loc.line and sameFile(b.file, s.loc.file): why = "breakpoint"
    if why == "":
      case d.mode
      of dmStep: why = "step"
      of dmNext:
        if S.stack.len <= d.depth: why = "next"
      of dmFinish:
        if S.stack.len < d.depth: why = "finish"
      of dmRun: discard
  if why != "": dbgStop(why)

proc dbgAbort(msg: string, l: Loc) =
  if S == nil or S.dbg == nil or not S.dbg.stopAtAbort or S.dbg.inStop: return
  if S.stack.len > 0:
    S.stack[^1].file = l.file
    S.stack[^1].line = l.line
  dbgStop("the program aborted: " & msg)

proc fmtVal*(v: Val, t: Ty, depth = 0): string =
  ## A value as the debugger shows it.
  case t.kind
  of tyInt:
    if t.signed or t.bits < 64: $v.i else: $cast[uint64](v.i)
  of tyBool: (if v.i != 0: "true" else: "false")
  of tyFloat: cFormat(-1, v.f)
  of tyStr:
    var q = "\""
    for ch in v.s[0 ..< min(v.s.len, 60)]:
      q.add (case ch
             of '"': "\\\""
             of '\n': "\\n"
             of '\\': "\\\\"
             else: $ch)
    if v.s.len > 60: q.add "..."
    q & "\""
  of tyStruct:
    var parts: seq[string]
    for k, f in t.fields:
      parts.add f.name & ": " & (if v.k == vkAgg and k < v.g.d.len: fmtVal(v.g.d[k], f.ty, depth + 1) else: "?")
    t.sname & "(" & parts.join(", ") & ")"
  of tyClass, tyWeak:
    if v.k != vkObj or v.o == nil: "NULL"
    elif depth >= 2: v.o.cls.sname & "{...}"
    else:
      var parts: seq[string]
      for k, f in fieldList(v.o.cls):
        parts.add f.name & ": " & (if k < v.o.cells.d.len: fmtVal(v.o.cells.d[k], f.ty, depth + 1) else: "?")
      v.o.cls.sname & "{" & parts.join(", ") & "}"
  of tyArray:
    if v.k != vkArr or v.a == nil: "NULL"
    else:
      var parts: seq[string]
      for x in v.a.cells.d[0 ..< min(v.a.cells.d.len, 12)]: parts.add fmtVal(x, t.elem, depth + 1)
      "[" & parts.join(", ") & (if v.a.cells.d.len > 12: ", ... (" & $v.a.cells.d.len & " items)" else: "") & "]"
  of tyEnum:
    if isPlainEnum(t): (if int(v.i) in 0 ..< t.variants.len: t.variants[int(v.i)].name else: $v.i)
    elif v.k == vkAgg and v.g.d.len > 0:
      let vi = int(v.g.d[0].i)
      if vi notin 0 ..< t.variants.len: "?"
      else:
        let vr = t.variants[vi]
        var parts: seq[string]
        for k, f in vr.fields: parts.add (if k + 1 < v.g.d.len: fmtVal(v.g.d[k + 1], f.ty, depth + 1) else: "?")
        vr.name & (if parts.len > 0: "(" & parts.join(", ") & ")" else: "")
    else: "?"
  of tyPtr:
    if v.p == nil and v.raw == 0: "NULL"
    elif v.p == nil: "0x" & toHex(v.raw, 12).strip(chars = {'0'}, trailing = false)
    else: "&cell[" & $v.off & "]"
  of tyOwn:
    if v.k == vkPtr and v.p != nil and v.off < v.p.d.len: "own(" & fmtVal(v.p.d[v.off], t.elem, depth + 1) & ")" else: "own(NULL)"
  of tyClosure: "<closure>"
  of tyFn: "<fn " & v.fn & ">"
  of tyVoid: "void"

type
  FrameInfo* = object
    fn*, file*: string
    line*: int
    locals*: seq[tuple[name, ty, text: string]]   ## parameters and variables in scope, newest binding of a name last

proc dbgFrames*(): seq[FrameInfo] =
  ## The calls in progress, innermost first.
  for k in countdown(S.stack.high, 0):
    let f = S.stack[k]
    var fi = FrameInfo(fn: f.fnName, file: f.file, line: f.line)
    for (n, i, ty) in f.names:
      if ty != nil and i < f.cells.d.len and not n.startsWith("tx_"):
        fi.locals.add (n, ty.name, fmtVal(f.cells.d[i], ty))
    result.add fi


type ReplFrame* = ref object
  frame: Frame

proc newReplFrame*(): ReplFrame = ReplFrame(frame: Frame(cells: Cells()))

proc dbgHandle*(i: int): ReplFrame =
  ## The i-th frame (0 = innermost) as something an expression can be evaluated in.
  ReplFrame(frame: S.stack[S.stack.high - i])

proc dbgLocalTypes*(i: int): seq[tuple[name: string, ty: Ty]] =
  ## The variables of frame i with their types, for the checker to resolve names against.
  let f = S.stack[S.stack.high - i]
  for (n, _, ty) in f.names:
    if ty != nil and not n.startsWith("tx_"): result.add (n, ty)

proc runReplIn*(rf: ReplFrame, prog: IProgram, show = ""): tuple[ok: bool, shown: string] =
  ## Run `repl_input` inside the frame `rf` of the running program (the debugger's `print`), keeping the session: the
  ## new program's functions are added, and an expression that makes a closure is refused (closure numbers would clash).
  if prog.closures.len != S.prog.closures.len:
    stderr.writeLine "texel: while debugging, an expression cannot create a closure"
    return (false, "")
  for fn in prog.funcs:           # the running program keeps its own functions (their source positions are the user's)
    if fn.name == "repl_input" or fn.name notin S.funcs: S.funcs[fn.name] = fn
  for c in prog.structs:
    if c.kind == tyClass and c.sname notin S.classes: S.classes[c.sname] = c
  let f = rf.frame
  let nm = f.names.len
  let nc = f.cells.d.len
  result = (true, "")
  try:
    discard execBody(f, S.funcs["repl_input"].body)
    flushOut()
    if show.len > 0:                       # the value of the variable the caller made, as the debugger shows values
      for k in countdown(f.names.high, 0):
        if f.names[k].n == show and f.names[k].ty != nil:
          result.shown = fmtVal(f.cells.d[f.names[k].i], f.names[k].ty)
          break
  except TxPanic as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg & " at " & e.where
    result.ok = false
  except TxUnsupported as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg
    result.ok = false
  f.names.setLen(nm)
  f.cells.d.setLen(nc)

proc runRepl*(rf: ReplFrame, prog: IProgram, dbg: Debugger = nil): bool =
  ## Run the body of `repl_input` in the session's frame. False when it aborted (the frame is put back).
  S = newSession(prog, @["repl"])
  S.dbg = dbg
  let f = rf.frame
  f.fnName = "repl_input"
  S.stack.add f
  let nm = f.names.len
  let nc = f.cells.d.len
  try:
    discard execBody(f, S.funcs["repl_input"].body)
    flushOut()
    return true
  except TxQuit:
    flushOut()
  except TxPanic as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg & " at " & e.where
  except TxUnsupported as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg
  f.names.setLen(nm)
  f.cells.d.setLen(nc)
  false

proc runMain*(prog: IProgram, args: seq[string], leakcheck = false, capture = false, dbg: Debugger = nil): tuple[code: int, output: string] =
  ## Run `main`. Output goes to stdout (or into `output` when `capture`); aborts print the same
  ## `texel: message at file:line` as the compiled program and give exit status 101.
  let startBlocks = liveBlocks
  let outer = S                    # a macro run while a program is being debugged must not replace its session
  S = newSession(prog, args)
  S.capture = capture
  S.dbg = dbg
  var code = 0
  try:
    if "main" notin S.funcs: raise newException(ValueError, "this program has no `main`")
    let r = callFn(S.funcs["main"], @[])
    if S.funcs["main"].ret.kind == tyInt: code = int(r.i)
    if leakcheck and S.live != 0:
      flushOut()
      stderr.writeLine "texel: leak: " & $S.live & " object(s) never released"
      code = 102
    elif leakcheck and liveBlocks != startBlocks:
      flushOut()
      stderr.writeLine "texel: leak: " & $(liveBlocks - startBlocks) & " block(s) from alloc never freed"
      code = 102
  except TxQuit:
    flushOut()
    code = 0
  except TxPanic as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg & " at " & e.where
    code = 101
  except TxUnsupported as e:
    flushOut()
    stderr.writeLine "texel: " & e.msg
    code = 3
  flushOut()
  result = (code, S.captured)
  if outer != nil: S = outer
