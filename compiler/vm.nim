## The interpreter on C's memory layout. Every value lives in real memory laid out exactly as the C backend's structs are
## (compiler/layout.nim, checked against the C compiler by tests/layout.sh): a struct is bytes, a class is a counted object
## with the `tx_obj` header, an array is `{ hdr; len; cap; data }`. Nothing is converted to call C, so libffi gets pointers
## straight into interpreter memory, a pointer can be cast to any type, and objects can be shared with compiled or jitted
## code. Reference counting follows runtime/rt.h rule for rule; the integer rules are the same helpers as interp.nim.
## Like every backend it imports only `ir` (and `layout`, `ffi`).
import std/[tables, strutils, os, math]
import ir, layout, ffi

type
  TxPanic* = object of CatchableError
    where*: string                ## "file:line", as the C runtime prints it
  TxUnsupported* = object of CatchableError
  TxQuit* = object of CatchableError
  W = uint64                      ## a scalar in a register: an integer (sign- or zero-extended), a float's bits, or an address

proc c_calloc(n, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}
proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}
proc c_realloc(p: pointer, n: csize_t): pointer {.importc: "realloc", header: "<stdlib.h>".}
proc c_malloc(n: csize_t): pointer {.importc: "malloc", header: "<stdlib.h>".}

proc ld[T](p: pointer): T {.inline.} = cast[ptr T](p)[]
proc st[T](p: pointer, v: T) {.inline.} = cast[ptr T](p)[] = v
proc `+!`(p: pointer, n: int): pointer {.inline.} = cast[pointer](cast[int](p) + n)
proc addrW(p: pointer): W {.inline.} = cast[W](p)
proc ptrW(w: W): pointer {.inline.} = cast[pointer](w)
proc iw(v: int64): W {.inline.} = cast[W](v)
proc wi(w: W): int64 {.inline.} = cast[int64](w)
proc fw(f: float64): W {.inline.} = cast[W](f)
proc wf(w: W): float64 {.inline.} = cast[float64](w)
proc bw(b: bool): W {.inline.} = (if b: 1 else: 0)

type
  Slot = tuple[name: string, a: pointer, ty: Ty]
  Frame = ref object
    names: seq[Slot]
    ret: pointer                  ## where `return` writes its value (nil for void)
    env: int                      ## a lambda: its closure id
    fnName: string                ## for the debugger
    file: string
    line: int                     ## the statement it is running
  Flow = enum fNext, fBreak, fCont, fRet

  DropKind = enum dkClass, dkArray, dkClosure, dkStr
  DropInfo = object
    kind: DropKind
    ty: Ty                        ## dkClass: the plain class; dkArray: the array type; dkClosure: nil
    code: pointer                 ## the C function stored in the object's header (C may call it)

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

  Session = ref object
    dbg: Debugger
    stack: seq[Frame]             ## the calls in progress, outermost first
    prog: IProgram
    funcs: Table[string, IFunc]
    sinks: seq[string]
    live: int
    inDrop: bool
    pending: seq[pointer]
    args: seq[string]
    capture: bool
    captured: string
    depth: int
    cloLay: seq[Layout]           ## per closure id - 1: the environment's layout
    globals: Table[string, pointer]   ## top-level variables: zeroed static memory

var S: Session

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


# ------------------------------------------------------------------ typed access to memory

proc isScalar(t: Ty): bool =
  case t.kind
  of tyStr, tyStruct: false
  of tyEnum: isPlainEnum(t)
  else: true

proc sizeOfT(t: Ty): int = layoutOf(t).size
proc alignOfT(t: Ty): int = max(layoutOf(t).align, 1)
proc intSize(t: Ty): int = (if t.sizeT: 8 else: max(t.bits div 8, 1))

proc loadW(p: pointer, t: Ty): W =
  case t.kind
  of tyVoid: 0
  of tyBool: bw(ld[uint8](p) != 0)
  of tyInt:
    case intSize(t)
    of 1: (if t.signed: iw(ld[int8](p)) else: W(ld[uint8](p)))
    of 2: (if t.signed: iw(ld[int16](p)) else: W(ld[uint16](p)))
    of 4: (if t.signed: iw(ld[int32](p)) else: W(ld[uint32](p)))
    else: ld[uint64](p)
  of tyFloat: (if t.bits == 32: fw(float64(ld[float32](p))) else: ld[uint64](p))
  of tyEnum: iw(ld[int32](p))
  else: ld[uint64](p)

proc storeW(p: pointer, t: Ty, w: W) =
  case t.kind
  of tyVoid: discard
  of tyBool: st[uint8](p, (if w != 0: 1'u8 else: 0'u8))
  of tyInt:
    case intSize(t)
    of 1: st[uint8](p, uint8(w and 0xff))
    of 2: st[uint16](p, uint16(w and 0xffff))
    of 4: st[uint32](p, uint32(w and 0xffffffff'u64))
    else: st[uint64](p, w)
  of tyFloat: (if t.bits == 32: st[float32](p, float32(wf(w))) else: st[uint64](p, w))
  of tyEnum: st[int32](p, int32(wi(w)))
  else: st[uint64](p, w)

# ------------------------------------------------------------------ the stack: locals, arguments and temporaries

const stkSize = 512 * 1024 * 1024
var stkBase, stkEnd, sp: uint

proc initStack() =
  if stkBase == 0:
    let m = c_calloc(csize_t(stkSize), 1)       # untouched pages cost nothing
    if m == nil: raise newException(ValueError, "interpreter: no memory for the stack")
    stkBase = cast[uint](m)
    stkEnd = stkBase + uint(stkSize)
    sp = stkBase

proc alignUpU(n: uint, a: int): uint = (n + uint(a) - 1) div uint(a) * uint(a)

proc push(n, align: int, l: Loc): pointer =
  ## `n` zeroed bytes on the interpreter's stack (freed by resetting `sp`)
  let a = alignUpU(sp, align)
  if a + uint(n) > stkEnd: panicAt("stack overflow", locText(l))
  zeroMem(cast[pointer](a), n)
  sp = a + uint(n)
  cast[pointer](a)

proc lookup(f: Frame, name: string): pointer =
  var k = f.names.len - 1
  while k >= 0:
    if f.names[k].name == name: return f.names[k].a
    dec k
  if S != nil and name in S.globals: return S.globals[name]
  raise newException(ValueError, "interpreter: unknown variable " & name)

# ------------------------------------------------------------------ raw blocks from alloc() (checked like the sanitizers would)

type Block = object
  base: uint
  size: int
  freed: bool
const guard = 16
var blocks: seq[Block]            ## sorted by base; freed blocks stay (as tombstones) to catch use after free
var liveBlocks = 0

proc blockAt(a: uint): int =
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
  if a < 4096: panic("invalid memory access (NULL pointer)", l)
  let i = blockAt(a)
  if i < 0: return                   # not ours (stack, objects, memory from C): unchecked
  let b = blocks[i]
  if a >= b.base + uint(b.size) + guard: return
  if b.freed: panic("invalid memory access (use after free)", l)
  if a + uint(len) > b.base + uint(b.size): panic("invalid memory access (out of bounds)", l)

proc allocBlock(bytes: int): uint =
  let m = c_calloc(csize_t(bytes + guard), 1)
  if m == nil: raise newException(TxPanic, "out of memory")
  let a = cast[uint](m)
  let i = blockAt(a)
  if i >= 0 and blocks[i].base == a: blocks[i] = Block(base: a, size: bytes)
  else: blocks.insert(Block(base: a, size: bytes), i + 1)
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
  else: c_free(cast[pointer](a))

var cstrCache: Table[string, pointer]
proc cstrOf(s: string): pointer =
  ## A NUL-terminated copy of `s` that stays valid for the whole run (one per distinct text).
  if s in cstrCache: return cstrCache[s]
  let m = alloc0(s.len + 1)
  if s.len > 0: copyMem(m, unsafeAddr s[0], s.len)
  cstrCache[s] = m
  m

# ------------------------------------------------------------------ counted objects (rt.h)

var dropInfos: seq[DropInfo]
var dropByKey: Table[string, int]
var dropByCode: Table[uint, int]

proc dropBody(p: pointer, info: DropInfo)
proc dropTramp(cif: ptr FfiCif, ret: pointer, args: ptr UncheckedArray[pointer], user: pointer) {.cdecl.} =
  ## C (or jitted texel code) calling an object's drop function
  dropBody(ld[pointer](args[0]), dropInfos[cast[int](user) - 1])

proc dropIdx(kind: DropKind, ty: Ty): int =
  let key = $kind & "/" & (if ty.isNil: "" else: ty.sname & "/" & $ty.kind & "/" & ty.name)
  if key in dropByKey: return dropByKey[key]
  dropInfos.add DropInfo(kind: kind, ty: ty)
  let i = dropInfos.high
  let code = makeCallback(addr ffiVoid, @[addr ffiPointer], dropTramp, cast[pointer](i + 1))
  dropInfos[i].code = code
  dropByKey[key] = i
  dropByCode[cast[uint](code)] = i
  i

proc newObj(size: int, di: int, l: Loc): pointer =
  let p = c_calloc(1, csize_t(size))
  if p == nil: panic("out of memory", l)
  st[int32](p +! objRc, 1)
  st[pointer](p +! objDrop, dropInfos[di].code)
  inc S.live
  p

proc freeObj(p: pointer) =
  dec S.live
  c_free(p)

proc retainP(p: pointer) {.inline.} =
  if p != nil: st[int32](p +! objRc, ld[int32](p +! objRc) + 1)

proc releaseAt(t: Ty, p: pointer)
proc retainAt(t: Ty, p: pointer)

proc infoOf(p: pointer): DropInfo =
  let c = cast[uint](ld[pointer](p +! objDrop))
  if c notin dropByCode: raise newException(ValueError, "interpreter: not a texel object")
  dropInfos[dropByCode[c]]

proc callMethod(fn: IFunc, selfp: pointer)

proc dropBody(p: pointer, info: DropInfo) =
  case info.kind
  of dkClass:
    # `Class__drop` methods run first (base class last), with the object kept alive
    var anc = info.ty
    var any = false
    while not anc.isNil:
      if (anc.sname & "__drop") in S.funcs: any = true
      anc = anc.super
    if any:
      st[int32](p +! objRc, 1)
      anc = info.ty
      while not anc.isNil:
        let nm = anc.sname & "__drop"
        if nm in S.funcs: callMethod(S.funcs[nm], p)
        anc = anc.super
      if ld[int32](p +! objRc) != 1: panicAt("an object was kept alive by its drop method", "drop")
      st[int32](p +! objRc, 0)
    let lay = instanceLayout(info.ty)
    var i = 0
    for (_, ft) in fieldList(info.ty):
      if needsRc(ft): releaseAt(ft, p +! lay.offsets[i])
      inc i
  of dkArray:
    let n = ld[int](p +! arrLen)
    let d = ld[pointer](p +! arrData)
    let el = info.ty.elem
    if needsRc(el):
      let es = sizeOfT(el)
      for i in 0 ..< n: releaseAt(el, d +! (i * es))
    st[int](p +! arrLen, 0)
    if d != nil:
      c_free(d)
      st[pointer](p +! arrData, nil)
  of dkClosure:
    let id = int(ld[uint64](p +! cloFn))
    let cl = S.prog.closures[id - 1]
    let lay = S.cloLay[id - 1]
    for k, f in cl.captures:
      if needsRc(f.ty): releaseAt(f.ty, p +! lay.offsets[k])
  of dkStr: discard

proc ownFree(elem: Ty, p: pointer) =
  if p == nil: return
  if needsRc(elem): releaseAt(elem, p)
  c_free(p)

proc releaseObj(p: pointer) =
  if p == nil: return
  let rc = ld[int32](p +! objRc) - 1
  st[int32](p +! objRc, rc)
  if rc != 0: return
  if S.inDrop:
    S.pending.add p
    return
  S.inDrop = true
  var q = p
  while true:
    let info = infoOf(q)
    st[int32](q +! objWeak, ld[int32](q +! objWeak) + 1)
    dropBody(q, info)
    let w = ld[int32](q +! objWeak) - 1
    st[int32](q +! objWeak, w)
    if w == 0: freeObj(q)
    if S.pending.len == 0: break
    q = S.pending.pop()
  S.inDrop = false

proc weakRetain(p: pointer) =
  if p != nil: st[int32](p +! objWeak, ld[int32](p +! objWeak) + 1)

proc weakRelease(p: pointer) =
  if p == nil: return
  let w = ld[int32](p +! objWeak) - 1
  st[int32](p +! objWeak, w)
  if w == 0 and ld[int32](p +! objRc) == 0: freeObj(p)

proc fieldTy(t: Ty, i: int): Ty = t.fields[i].ty

proc retainAt(t: Ty, p: pointer) =
  case t.kind
  of tyClass, tyArray, tyClosure: retainP(ld[pointer](p))
  of tyStr: retainP(ld[pointer](p +! 16))
  of tyWeak: weakRetain(ld[pointer](p))
  of tyOwn: raise newException(ValueError, "interpreter: an own value was copied")
  of tyStruct:
    if t.cname.len == 0:
      let l = layoutOf(t)
      for i, f in t.fields:
        if needsRc(f.ty): retainAt(f.ty, p +! l.offsets[i])
  of tyEnum:
    if not isPlainEnum(t):
      let tag = int(ld[int32](p))
      for j, f in t.variants[tag].fields:
        if needsRc(f.ty): retainAt(f.ty, p +! variantFieldOffset(t, tag, j))
  else: discard

proc releaseAt(t: Ty, p: pointer) =
  case t.kind
  of tyClass, tyArray, tyClosure: releaseObj(ld[pointer](p))
  of tyStr: releaseObj(ld[pointer](p +! 16))
  of tyWeak: weakRelease(ld[pointer](p))
  of tyOwn: ownFree(t.elem, ld[pointer](p))
  of tyStruct:
    if t.cname.len == 0:
      let l = layoutOf(t)
      for i, f in t.fields:
        if needsRc(f.ty): releaseAt(f.ty, p +! l.offsets[i])
  of tyEnum:
    if not isPlainEnum(t):
      let tag = int(ld[int32](p))
      for j, f in t.variants[tag].fields:
        if needsRc(f.ty): releaseAt(f.ty, p +! variantFieldOffset(t, tag, j))
  else: discard

# ------------------------------------------------------------------ strings and arrays in memory

proc strBytes(p: pointer): string =
  let n = ld[int](p +! 8)
  result = newString(n)
  if n > 0: copyMem(addr result[0], ld[pointer](p), n)

proc setStr(dst: pointer, data: pointer, n: int, own: pointer) =
  st[pointer](dst, data)
  st[int](dst +! 8, n)
  st[pointer](dst +! 16, own)

proc newStr(dst: pointer, s: openArray[char], l: Loc) =
  ## tx_str_new: a counted buffer holding a copy of `s` and a NUL
  let di = dropIdx(dkStr, nil)
  let o = newObj(objHeader + s.len + 1, di, l)
  if s.len > 0: copyMem(o +! objHeader, unsafeAddr s[0], s.len)
  setStr(dst, o +! objHeader, s.len, o)

proc arrLenOf(a: pointer): int = ld[int](a +! arrLen)

proc newArray(arrTy: Ty, cap: int, l: Loc): pointer =
  let a = newObj(arrSize, dropIdx(dkArray, arrTy), l)
  if cap > 0:
    let d = c_calloc(csize_t(cap), csize_t(max(sizeOfT(arrTy.elem), 1)))
    if d == nil: panic("out of memory", l)
    st[pointer](a +! arrData, d)
    st[int](a +! arrCap, cap)
  a

proc arrPush(arrTy: Ty, a: pointer, v: pointer, l: Loc) =
  let es = max(sizeOfT(arrTy.elem), 1)
  let n = arrLenOf(a)
  var cap = ld[int](a +! arrCap)
  if n == cap:
    let ncap = (if cap > 0: cap * 2 else: 4)
    if ncap < cap or ncap > high(int) div es: panic("array too large", l)
    let d = c_realloc(ld[pointer](a +! arrData), csize_t(ncap * es))
    if d == nil: panic("out of memory", l)
    zeroMem(d +! (cap * es), (ncap - cap) * es)
    st[pointer](a +! arrData, d)
    st[int](a +! arrCap, ncap)
    cap = ncap
  copyMem(ld[pointer](a +! arrData) +! (n * es), v, es)
  st[int](a +! arrLen, n + 1)

# ------------------------------------------------------------------ C calls (libffi) and callbacks

proc evalW(f: Frame, e: IExpr): W
proc evalInto(f: Frame, e: IExpr, dst: pointer)
proc place(f: Frame, e: IExpr): pointer
proc invoke(fn: IFunc, slots: openArray[pointer], dst: pointer)
proc execBody(f: Frame, body: seq[IStmt]): Flow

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
var cbByCode: Table[uint, string]

proc trampoline(cif: ptr FfiCif, ret: pointer, args: ptr UncheckedArray[pointer], user: pointer) {.cdecl.} =
  ## C calls a texel function: copy the arguments out of C's registers into a frame, run it, write the result back.
  let rec = cbs[cast[int](user) - 1]
  let sp0 = sp
  var slots: seq[pointer]
  for i, pt in rec.ty.params:
    let slot = push(sizeOfT(pt), alignOfT(pt), rec.loc)
    copyMem(slot, args[i], sizeOfT(pt))
    slots.add slot
  let rt = rec.ty.ret
  let dst = push(max(sizeOfT(rt), 16), 16, rec.loc)
  invoke(S.funcs[rec.fn], slots, dst)
  case rt.kind
  of tyVoid: discard
  of tyInt, tyBool, tyEnum:      # libffi wants integers widened to a full word
    var w = loadW(dst, rt)
    copyMem(ret, addr w, 8)
  else: copyMem(ret, dst, sizeOfT(rt))
  sp = sp0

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
  cbByCode[cast[uint](code)] = name
  code

proc callNative(fnp: pointer, nfixed: int, argTys: seq[Ty], argMem: seq[pointer], rt: Ty, dst: pointer, name: string, l: Loc) =
  var types: seq[ptr FfiType]
  for i, t in argTys:
    types.add (if t.kind == tyBool and nfixed >= 0 and i >= nfixed: addr ffiSint32 else: ffiOf(t))
  let ret = alloc0(max(sizeOfT(rt), 16))
  let ok = callC(fnp, ffiOf(rt), types, argMem, nfixed, ret)
  if ok and dst != nil and sizeOfT(rt) > 0: copyMem(dst, ret, sizeOfT(rt))
  dealloc(ret)
  if not ok: unsupported("libffi cannot call " & name & " with this signature", l)

proc evalArgMems(f: Frame, args: seq[IExpr]): tuple[tys: seq[Ty], mem: seq[pointer]] =
  for a in args:
    let m = push(max(sizeOfT(a.ty), 8), max(alignOfT(a.ty), 8), a.loc)
    evalInto(f, a, m)
    sp = cast[uint](m) + uint(max(sizeOfT(a.ty), 8))
    result.tys.add a.ty
    result.mem.add m

proc cCall(f: Frame, e: IExpr, dst: pointer) =
  # the few C math functions the interpreter does itself (fast, and no libffi needed)
  template f1(op: untyped) =
    storeW(dst, e.ty, fw(op(wf(evalW(f, e.args[0])))))
  case e.sval
  of "sqrt": f1(sqrt)
  of "sin": f1(sin)
  of "cos": f1(cos)
  of "tan": f1(tan)
  of "floor": f1(floor)
  of "ceil": f1(ceil)
  of "fabs": f1(abs)
  of "fflush":
    if not S.capture: stdout.flushFile
    storeW(dst, e.ty, 0)
  else:
    let fnp = findSymbol(e.sval)
    if fnp == nil:
      unsupported("the C function " & e.sval & " has no symbol in the libraries loaded (a macro or a `static inline` function, or a " &
                  "library missing from -l); compiled programs get it from the header", e.loc)
    let (tys, mem) = evalArgMems(f, e.args)
    callNative(fnp, int(e.ival), tys, mem, e.ty, dst, e.sval, e.loc)

# ------------------------------------------------------------------ places

const placeKinds = {ieVar, ieField, ieDeref, ieIndex, ieArrAt, ieEnvField, ieVarField}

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

proc variantFieldIdx(t: Ty, vi: int, name: string): int =
  for j, f in t.variants[vi].fields:
    if f.name == name: return j
  raise newException(ValueError, "interpreter: no variant field " & name)

proc addrOfExpr(f: Frame, e: IExpr): pointer =
  ## The address of an lvalue, or of a temporary holding an rvalue
  if e.kind in placeKinds: return place(f, e)
  result = push(max(sizeOfT(e.ty), 8), max(alignOfT(e.ty), 8), e.loc)
  evalInto(f, e, result)

proc place(f: Frame, e: IExpr): pointer =
  case e.kind
  of ieVar: lookup(f, e.sval)
  of ieField:
    let b = e.args[0]
    if b.ty.kind == tyClass:
      let o = ptrW(evalW(f, b))
      if o == nil: panic("null reference", e.loc)
      o +! fieldOffset(b.ty, fieldIndex(b.ty, e.sval))
    else:
      addrOfExpr(f, b) +! fieldOffset(b.ty, structIndex(b.ty, e.sval))
  of ieDeref:
    let p = evalW(f, e.args[0])
    checkAccess(p, max(sizeOfT(e.ty), 1), e.loc)
    ptrW(p)
  of ieIndex:
    let p = evalW(f, e.args[0])
    let n = wi(evalW(f, e.args[1]))
    let a = p + cast[uint64](n * int64(sizeOfT(e.ty)))
    checkAccess(a, max(sizeOfT(e.ty), 1), e.loc)
    ptrW(a)
  of ieArrAt:
    let a = ptrW(evalW(f, e.args[0]))
    if a == nil: panic("null reference", e.loc)
    let i = wi(evalW(f, e.args[1]))
    if i < 0 or uint64(i) >= uint64(arrLenOf(a)): panic("index out of bounds", e.loc)
    ld[pointer](a +! arrData) +! (int(i) * sizeOfT(e.ty))
  of ieEnvField:
    let env = ld[pointer](lookup(f, "tx_env"))
    env +! S.cloLay[f.env - 1].offsets[parseInt(e.sval)]
  of ieVarField:
    let b = e.args[0]
    addrOfExpr(f, b) +! variantFieldOffset(b.ty, int(e.ival), variantFieldIdx(b.ty, int(e.ival), e.sval))
  else: addrOfExpr(f, e)

# ------------------------------------------------------------------ expressions

proc dispatch(e: IExpr, recv: pointer): IFunc =
  ## The version of a method that the receiver's own class runs
  if recv != nil:
    var cur = infoOf(recv).ty
    while not cur.isNil:
      let nm = cur.sname & "__" & e.vname
      if nm in S.funcs and not S.funcs[nm].abstract: return S.funcs[nm]
      cur = cur.super
  S.funcs[e.sval]

proc doCall(f: Frame, e: IExpr, dst: pointer) =
  let sp0 = sp
  var fn = S.funcs[e.sval]
  sp = alignUpU(sp, 16)
  var slots = newSeq[pointer](fn.params.len)
  for i, p in fn.params:
    let sz = sizeOfT(p.ty)
    let slot = push(sz, alignOfT(p.ty), e.loc)
    evalInto(f, e.args[i], slot)
    sp = cast[uint](slot) + uint(sz)
    slots[i] = slot
  if e.vcls.len > 0: fn = dispatch(e, ld[pointer](slots[0]))
  invoke(fn, slots, dst)
  sp = sp0

proc callClosure(f: Frame, e: IExpr, dst: pointer) =
  let sp0 = sp
  let clo = ptrW(evalW(f, e.args[0]))
  if clo == nil: panic("null reference", e.loc)
  let id = int(ld[uint64](clo +! cloFn))
  let fn = S.funcs[S.prog.closures[id - 1].lambda]
  sp = alignUpU(sp, 16)
  var slots = newSeq[pointer](fn.params.len)
  for i, p in fn.params:
    let sz = sizeOfT(p.ty)
    let slot = push(sz, alignOfT(p.ty), e.loc)
    if i == 0: st[pointer](slot, clo)
    else: evalInto(f, e.args[i], slot)
    sp = cast[uint](slot) + uint(sz)
    slots[i] = slot
  invoke(fn, slots, dst)
  sp = sp0

proc callPtr(f: Frame, e: IExpr, dst: pointer) =
  let sp0 = sp
  let fp = evalW(f, e.args[0])
  if fp == 0: panic("call through an invalid function pointer", e.loc)
  if fp in cbByCode:
    let fn = S.funcs[cbByCode[fp]]
    sp = alignUpU(sp, 16)
    var slots = newSeq[pointer](fn.params.len)
    for i, p in fn.params:
      let sz = sizeOfT(p.ty)
      let slot = push(sz, alignOfT(p.ty), e.loc)
      evalInto(f, e.args[i + 1], slot)
      sp = cast[uint](slot) + uint(sz)
      slots[i] = slot
    invoke(fn, slots, dst)
  else:
    let (tys, mem) = evalArgMems(f, e.args[1 .. ^1])
    callNative(ptrW(fp), -1, tys, mem, e.ty, dst, "a function pointer", e.loc)
  sp = sp0

proc callMethod(fn: IFunc, selfp: pointer) =
  let sp0 = sp
  let slot = push(8, 8, fn.loc)
  st[pointer](slot, selfp)
  invoke(fn, [slot], nil)
  sp = sp0

proc invoke(fn: IFunc, slots: openArray[pointer], dst: pointer) =
  if fn.abstract: raise newException(ValueError, "interpreter: call of an interface method " & fn.name)
  inc S.depth
  if S.depth > 5000: panicAt("stack overflow (the interpreter allows 5000 nested calls)", locText(fn.loc))
  let f = Frame(fnName: fn.name, ret: dst, env: fn.env, file: fn.loc.file)
  for i, p in fn.params: f.names.add (p.name, slots[i], p.ty)
  if dst != nil: zeroMem(dst, sizeOfT(fn.ret))
  S.stack.add f
  if S.dbg != nil and fn.name in S.dbg.fnBreaks: S.dbg.stopNext = true
  discard execBody(f, fn.body)
  S.stack.setLen(S.stack.len - 1)
  dec S.depth

proc evalBin(f: Frame, e: IExpr): W =
  let t = e.args[0].ty
  case e.op
  of opLAnd:
    if evalW(f, e.args[0]) == 0: return 0
    return bw(evalW(f, e.args[1]) != 0)
  of opLOr:
    if evalW(f, e.args[0]) != 0: return 1
    return bw(evalW(f, e.args[1]) != 0)
  else: discard
  let a = evalW(f, e.args[0])
  let b = evalW(f, e.args[1])
  case e.op
  of opEq, opNe, opLt, opLe, opGt, opGe:
    if t.kind == tyFloat:
      let x = wf(a)
      let y = wf(b)
      return bw(case e.op
                of opEq: x == y
                of opNe: x != y
                of opLt: x < y
                of opLe: x <= y
                of opGt: x > y
                else: x >= y)
    if t.kind == tyPtr or t.kind == tyFn:
      return bw(case e.op
                of opEq: a == b
                of opNe: a != b
                of opLt: a < b
                of opLe: a <= b
                of opGt: a > b
                else: a >= b)
    if not isScalar(t): unsupported("comparison of " & t.name, e.loc)
    return bw(cmpInts(e.op, wi(a), wi(b), t))
  else: discard
  if t.kind == tyFloat:
    let x = wf(a)
    let y = wf(b)
    return fw(fl(case e.op
                 of opAdd: x + y
                 of opSub: x - y
                 of opMul: x * y
                 else: x / y, t))
  let x = wi(a)
  let y = wi(b)
  case e.op
  of opAdd, opSub, opMul, opDiv, opMod, opShl, opShr: iw(arithInt(e.op, x, y, t, e.loc))
  of opWAdd: iw(wrapInt(x +% y, t))
  of opWSub: iw(wrapInt(x -% y, t))
  of opWMul: iw(wrapInt(x *% y, t))
  of opSAdd, opSSub, opSMul: iw(satInt(e.op, x, y, t))
  of opAnd: iw(wrapInt(x and y, t))
  of opOr: iw(wrapInt(x or y, t))
  of opXor: iw(wrapInt(x xor y, t))
  else: 0

proc castW(f: Frame, e: IExpr): W =
  let a = e.args[0]
  let v = evalW(f, a)
  let src = a.ty
  let dst = e.ty
  case dst.kind
  of tyInt:
    case src.kind
    of tyFloat: iw(f2i(wf(v), dst, e.loc))
    of tyInt, tyBool, tyEnum: iw(wrapInt(wi(v), dst))
    else: v
  of tyFloat:
    case src.kind
    of tyFloat: fw(fl(wf(v), dst))
    of tyInt:
      if not src.signed and src.bits == 64: fw(fl(float64(v), dst))
      else: fw(fl(float64(wi(v)), dst))
    else: v
  of tyBool: bw(if src.kind == tyFloat: wf(v) != 0.0 else: v != 0)
  else: v

proc isA(p: pointer, target: Ty): bool = p != nil and isSubclass(infoOf(p).ty, target)

proc evalBuiltin(f: Frame, e: IExpr, dst: pointer) =
  template ret(w: W) =
    if dst != nil: storeW(dst, e.ty, w)
  template strArg(i: int): pointer = addrOfExpr(f, e.args[i])
  case e.builtin
  of bWriteStr: putStr(strBytes(strArg(0)))
  of bWriteInt: putStr($wi(evalW(f, e.args[0])))
  of bWriteUint: putStr($evalW(f, e.args[0]))
  of bWriteFloat: putStr(cFormat(int(e.ival), wf(evalW(f, e.args[0]))))
  of bWriteBool: putStr(if evalW(f, e.args[0]) != 0: "true" else: "false")
  of bNewline: putStr("\n")
  of bStrEq:
    let a = strArg(0)
    let b = strArg(1)
    let n = ld[int](a +! 8)
    ret bw(n == ld[int](b +! 8) and (n == 0 or equalMem(ld[pointer](a), ld[pointer](b), n)))
  of bStrCmp:
    let a = strArg(0)
    let b = strArg(1)
    let na = ld[int](a +! 8)
    let nb = ld[int](b +! 8)
    let n = min(na, nb)
    var c = 0
    if n > 0: c = cmpMem(ld[pointer](a), ld[pointer](b), n)
    ret iw(if c != 0: (if c < 0: -1 else: 1) else: (if na < nb: -1 elif na > nb: 1 else: 0))
  of bStrSlice:
    let s = strArg(0)
    let lo = wi(evalW(f, e.args[1]))
    let hi = wi(evalW(f, e.args[2]))
    if lo < 0 or hi < lo or hi > int64(ld[int](s +! 8)): panic("string slice out of bounds", e.loc)
    let n = int(hi - lo)
    var tmp = newString(n)
    if n > 0: copyMem(addr tmp[0], ld[pointer](s) +! int(lo), n)
    newStr(dst, tmp, e.loc)
  of bStrFrom:
    let p = ptrW(evalW(f, e.args[0]))
    let n = int(evalW(f, e.args[1]))
    var tmp = newString(n)
    if n > 0: copyMem(addr tmp[0], p, n)
    newStr(dst, tmp, e.loc)
  of bStrLen: ret W(ld[int](strArg(0) +! 8))
  of bStrAt:
    let s = strArg(0)
    let i = wi(evalW(f, e.args[1]))
    if i < 0 or uint64(i) >= uint64(ld[int](s +! 8)): panic("index out of bounds", e.loc)
    ret W(ld[uint8](ld[pointer](s) +! int(i)))
  of bStrCat:
    let a = strArg(0)
    let b = strArg(1)
    let na = ld[int](a +! 8)
    let nb = ld[int](b +! 8)
    let di = dropIdx(dkStr, nil)
    let o = newObj(objHeader + na + nb + 1, di, e.loc)
    if na > 0: copyMem(o +! objHeader, ld[pointer](a), na)
    if nb > 0: copyMem(o +! (objHeader + na), ld[pointer](b), nb)
    setStr(dst, o +! objHeader, na + nb, o)
  of bArrLen:
    let a = ptrW(evalW(f, e.args[0]))
    ret W(if a == nil: 0 else: arrLenOf(a))
  of bArrPtr:
    let a = ptrW(evalW(f, e.args[0]))
    ret (if a == nil or arrLenOf(a) == 0: 0'u64 else: addrW(ld[pointer](a +! arrData)))
  of bStrCStr: ret addrW(ld[pointer](strArg(0)))
  of bArgCount: ret W(S.args.len)
  of bArg:
    let i = wi(evalW(f, e.args[0]))
    if i < 0 or i >= int64(S.args.len): panic("argument number out of range", e.loc)
    setStr(dst, cstrOf(S.args[int(i)]), S.args[int(i)].len, nil)
  of bHash:
    let a = e.args[0]
    if a.ty.kind == tyStr: ret hashStr(strBytes(strArg(0)))
    else: ret hashU64(evalW(f, a))
  of bPanic:
    if e.args.len > 0: panic(strBytes(strArg(0)), e.loc)
    panic(e.sval, e.loc)
  of bWeakNew:
    let p = ptrW(evalW(f, e.args[0]))
    weakRetain(p)
    ret addrW(p)
  of bWeakGet:
    let p = ptrW(evalW(f, e.args[0]))
    if p == nil or ld[int32](p +! objRc) == 0: ret 0
    else:
      retainP(p)
      ret addrW(p)
  of bArrPush:
    let a = ptrW(evalW(f, e.args[0]))
    if a == nil: panic("null reference", e.loc)
    let v = addrOfExpr(f, e.args[1])
    arrPush(e.args[0].ty, a, v, e.loc)
  of bArrPop:
    let a = ptrW(evalW(f, e.args[0]))
    let n = (if a == nil: 0 else: arrLenOf(a))
    if n == 0: panic("pop from an empty array", e.loc)
    let es = sizeOfT(e.ty)
    copyMem(dst, ld[pointer](a +! arrData) +! ((n - 1) * es), es)
    st[int](a +! arrLen, n - 1)
  of bAlloc:
    let n = evalW(f, e.args[0])
    let sz = uint64(max(sizeOfT(e.tyArg), 1))
    if n > 1'u64 shl 31 or (n != 0 and sz > (1'u64 shl 40) div n): panic("out of memory", e.loc)
    ret W(allocBlock(int(n * sz)))
  of bFree:
    freeBlock(uint(evalW(f, e.args[0])), e.loc)

const dstKinds = {ieCall, ieCallClosure, ieCallPtr, ieCCall, ieBuiltin, ieInterp, ieStr, ieVarField, ieCVar}

proc evalW(f: Frame, e: IExpr): W =
  case e.kind
  of ieNone: 0
  of ieInt, ieBool: iw(e.ival)
  of ieFloat: fw(fl(e.fval, e.ty))
  of ieVar, ieField, ieDeref, ieIndex, ieArrAt, ieEnvField: loadW(place(f, e), e.ty)
  of ieUnary:
    let a = evalW(f, e.args[0])
    case e.uop
    of uoNot: bw(a == 0)
    of uoBitNot: iw(wrapInt(not wi(a), e.ty))
    of uoNeg:
      if e.ty.kind == tyFloat: fw(-wf(a))
      elif e.ty.signed:
        if wi(a) == intMin(e.ty): ovf(e.loc)
        iw(-wi(a))
      else: iw(wrapInt(0 -% wi(a), e.ty))
  of ieBinary: evalBin(f, e)
  of ieCast: castW(f, e)
  of ieSelect:
    if evalW(f, e.args[0]) != 0: evalW(f, e.args[1]) else: evalW(f, e.args[2])
  of ieTagOf:
    if isPlainEnum(e.args[0].ty): evalW(f, e.args[0])
    else: iw(ld[int32](addrOfExpr(f, e.args[0])))
  of ieAddr: addrW(place(f, e.args[0]))
  of ieNull: 0
  of ieSizeof: W(max(sizeOfT(e.tyArg), 1))
  of ieFnRef: addrW(callbackFor(e.sval, e.ty, e.loc))
  of ieCStr: addrW(cstrOf(e.sval))
  of ieNew:
    let pc = plainClass(e.ty)
    let lay = instanceLayout(pc)
    let o = newObj(lay.size, dropIdx(dkClass, pc), e.loc)
    for k, a in e.args: evalInto(f, a, o +! lay.offsets[k])
    addrW(o)
  of ieClosure:
    let id = int(e.ival)
    let lay = S.cloLay[id - 1]
    let o = newObj(lay.size, dropIdx(dkClosure, nil), e.loc)
    st[uint64](o +! cloFn, uint64(id))
    for k, a in e.args: evalInto(f, a, o +! lay.offsets[k])
    addrW(o)
  of ieBox:
    let v = e.args[0]
    let p = c_malloc(csize_t(max(sizeOfT(v.ty), 1)))
    if p == nil: panic("out of memory", e.loc)
    zeroMem(p, max(sizeOfT(v.ty), 1))
    evalInto(f, v, p)
    addrW(p)
  of ieTake:
    let p = place(f, e.args[0])
    let w = loadW(p, e.ty)
    zeroMem(p, sizeOfT(e.ty))
    w
  of ieRetain:
    let w = evalW(f, e.args[0])
    case e.args[0].ty.kind
    of tyClass, tyArray, tyClosure: retainP(ptrW(w))
    of tyWeak: weakRetain(ptrW(w))
    of tyOwn: raise newException(ValueError, "interpreter: an own value was copied")
    else: discard
    w
  of ieNullCheck:
    let w = evalW(f, e.args[0])
    if w == 0: panic("null reference", e.loc)
    w
  of ieIsA: bw(isA(ptrW(evalW(f, e.args[0])), e.tyArg))
  of ieDowncast:
    let p = ptrW(evalW(f, e.args[0]))
    if isA(p, e.tyArg): addrW(p)
    elif e.ty.nullable: 0
    elif p == nil: panic("null reference", e.loc)
    else: panic("this object is not a " & e.tyArg.sname, e.loc)
  of ieArrayLit:
    let n = e.args.len
    let a = newArray(e.ty, n, e.loc)
    let es = sizeOfT(e.ty.elem)
    for i, x in e.args:
      evalInto(f, x, ld[pointer](a +! arrData) +! (i * es))
      st[int](a +! arrLen, i + 1)
    addrW(a)
  of ieVariantNew: iw(e.ival)           # a plain enum
  of ieStructLit: raise newException(ValueError, "interpreter: aggregate in a scalar position")
  of dstKinds:
    var tmp: array[2, W]
    evalInto(f, e, addr tmp[0])
    loadW(addr tmp[0], e.ty)

proc ownsWord(e: IExpr): bool = isScalar(e.ty) and e.kind notin dstKinds

proc evalInto(f: Frame, e: IExpr, dst: pointer) =
  if ownsWord(e):
    storeW(dst, e.ty, evalW(f, e))
    return
  case e.kind
  of ieNone, ieNull: zeroMem(dst, sizeOfT(e.ty))
  of ieVar, ieField, ieDeref, ieIndex, ieArrAt, ieEnvField:
    copyMem(dst, place(f, e), sizeOfT(e.ty))
  of ieCall: doCall(f, e, dst)
  of ieCallClosure: callClosure(f, e, dst)
  of ieCallPtr: callPtr(f, e, dst)
  of ieCCall: cCall(f, e, dst)
  of ieBuiltin: evalBuiltin(f, e, dst)
  of ieInterp:
    S.sinks.add ""
    for a in e.args:
      let sp0 = sp
      let m = push(max(sizeOfT(a.ty), 8), 16, a.loc)
      evalInto(f, a, m)
      sp = sp0
    newStr(dst, S.sinks.pop(), e.loc)
  of ieStr: setStr(dst, cstrOf(e.sval), e.sval.len, nil)
  of ieSelect:
    if evalW(f, e.args[0]) != 0: evalInto(f, e.args[1], dst) else: evalInto(f, e.args[2], dst)
  of ieStructLit:
    zeroMem(dst, sizeOfT(e.ty))
    let lay = layoutOf(e.ty)
    for k in 0 ..< e.ty.fields.len:
      if k < e.args.len and not e.args[k].isNil: evalInto(f, e.args[k], dst +! lay.offsets[k])
  of ieVariantNew:
    zeroMem(dst, sizeOfT(e.ty))
    st[int32](dst, int32(e.ival))
    for j, a in e.args: evalInto(f, a, dst +! variantFieldOffset(e.ty, int(e.ival), j))
  of ieVarField: copyMem(dst, place(f, e), sizeOfT(e.ty))
  of ieRetain:
    evalInto(f, e.args[0], dst)
    retainAt(e.args[0].ty, dst)
  of ieTake:
    let p = place(f, e.args[0])
    copyMem(dst, p, sizeOfT(e.ty))
    zeroMem(p, sizeOfT(e.ty))
  of ieCVar:
    let p = findSymbol(e.sval)
    if p == nil: unsupported("the C variable " & e.sval & " has no symbol in the libraries loaded", e.loc)
    copyMem(dst, p, sizeOfT(e.ty))
  else: raise newException(ValueError, "interpreter: cannot evaluate " & $e.kind & " into memory")

proc evalDiscard(f: Frame, e: IExpr) =
  let sp0 = sp
  let m = push(max(sizeOfT(e.ty), 8), 16, e.loc)
  evalInto(f, e, m)
  sp = sp0

# ------------------------------------------------------------------ statements

proc exec(f: Frame, s: IStmt): Flow

proc scoped(f: Frame, body: seq[IStmt]): Flow =
  let nm = f.names.len
  let sp0 = sp
  result = execBody(f, body)
  f.names.setLen(nm)
  sp = sp0

proc dbgStep(f: Frame, s: IStmt)

proc exec(f: Frame, s: IStmt): Flow =
  let sp0 = sp
  if S.dbg != nil: dbgStep(f, s)
  case s.kind
  of isVar:
    let sz = sizeOfT(s.ty)
    let slot = push(sz, alignOfT(s.ty), s.loc)
    if not s.a.isNil: evalInto(f, s.a, slot)
    f.names.add (s.name, slot, s.ty)
    sp = cast[uint](slot) + uint(sz)
    return fNext
  of isAssign:
    let ty = s.a.ty
    if isScalar(ty):
      let w = evalW(f, s.b)
      storeW(place(f, s.a), ty, w)
    else:
      let tmp = push(max(sizeOfT(ty), 8), 16, s.loc)
      evalInto(f, s.b, tmp)
      copyMem(place(f, s.a), tmp, sizeOfT(ty))
    result = fNext
  of isIf:
    result = (if evalW(f, s.a) != 0: scoped(f, s.body) else: scoped(f, s.els))
  of isWhile:
    result = fNext
    while evalW(f, s.a) != 0:
      if S.dbg != nil: f.line = 0           # each pass through the body is a new line for the debugger
      case scoped(f, s.body)
      of fBreak: break
      of fRet:
        result = fRet
        break
      of fNext, fCont: discard
  of isForRange:
    let lo = wi(evalW(f, s.a))
    let hi = wi(evalW(f, s.b))
    let t = s.ty
    let nm = f.names.len
    let slot = push(sizeOfT(t), alignOfT(t), s.loc)
    f.names.add (s.name, slot, t)
    let sp1 = sp
    var done = (if s.inclusive: cmpInts(opGt, lo, hi, t) else: not cmpInts(opLt, lo, hi, t))
    var cur = lo
    result = fNext
    while not done:
      storeW(slot, t, iw(cur))
      if S.dbg != nil: f.line = 0
      case scoped(f, s.body)
      of fBreak: break
      of fRet:
        result = fRet
        break
      of fNext, fCont: discard
      cur = wi(loadW(slot, t))
      if s.inclusive:
        done = cur == hi
        if not done: cur = wrapInt(cur + 1, t)
      else:
        cur = wrapInt(cur + 1, t)
        done = not cmpInts(opLt, cur, hi, t)
    f.names.setLen(nm)
    sp = sp1
  of isBreak: result = fBreak
  of isContinue: result = fCont
  of isReturn:
    if not s.a.isNil:
      if f.ret != nil: evalInto(f, s.a, f.ret)
      else: evalDiscard(f, s.a)
    result = fRet
  of isExpr:
    evalDiscard(f, s.a)
    result = fNext
  of isRelease:
    let tmp = push(max(sizeOfT(s.a.ty), 8), 16, s.loc)
    evalInto(f, s.a, tmp)
    releaseAt(s.a.ty, tmp)
    result = fNext
  of isBlock: result = scoped(f, s.body)
  sp = sp0

proc execBody(f: Frame, body: seq[IStmt]): Flow =
  for s in body:
    let fl = exec(f, s)
    if fl != fNext: return fl
  fNext

# ------------------------------------------------------------------ debugging (compiler/dbg.nim is the prompt)

proc flushOut() =
  if S.capture: return
  stdout.flushFile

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

proc fmtVal*(p: pointer, t: Ty, depth = 0): string =
  ## The value stored at `p`, as the debugger shows it.
  case t.kind
  of tyInt:
    let w = loadW(p, t)
    if t.signed or t.bits < 64: $wi(w) else: $w
  of tyBool: (if loadW(p, t) != 0: "true" else: "false")
  of tyFloat: cFormat(-1, wf(loadW(p, t)))
  of tyStr:
    let s = strBytes(p)
    var q = "\""
    for ch in s[0 ..< min(s.len, 60)]:
      q.add (case ch
             of '"': "\\\""
             of '\n': "\\n"
             of '\\': "\\\\"
             else: $ch)
    if s.len > 60: q.add "..."
    q & "\""
  of tyStruct:
    var parts: seq[string]
    let lay = layoutOf(t)
    for k, f in t.fields: parts.add f.name & ": " & fmtVal(p +! lay.offsets[k], f.ty, depth + 1)
    t.sname & "(" & parts.join(", ") & ")"
  of tyClass, tyWeak:
    let o = ld[pointer](p)
    if o == nil: "NULL"
    else:
      let cls = infoOf(o).ty
      if depth >= 2: cls.sname & "{...}"
      else:
        var parts: seq[string]
        let lay = instanceLayout(cls)
        for k, f in fieldList(cls): parts.add f.name & ": " & fmtVal(o +! lay.offsets[k], f.ty, depth + 1)
        cls.sname & "{" & parts.join(", ") & "}"
  of tyArray:
    let a = ld[pointer](p)
    if a == nil: "NULL"
    else:
      let n = arrLenOf(a)
      let es = sizeOfT(t.elem)
      var parts: seq[string]
      for i in 0 ..< min(n, 12): parts.add fmtVal(ld[pointer](a +! arrData) +! (i * es), t.elem, depth + 1)
      "[" & parts.join(", ") & (if n > 12: ", ... (" & $n & " items)" else: "") & "]"
  of tyEnum:
    if isPlainEnum(t):
      let v = int(wi(loadW(p, t)))
      if v in 0 ..< t.variants.len: t.variants[v].name else: $v
    else:
      let vi = int(ld[int32](p))
      if vi notin 0 ..< t.variants.len: "?"
      else:
        let vr = t.variants[vi]
        var parts: seq[string]
        for k, f in vr.fields: parts.add fmtVal(p +! variantFieldOffset(t, vi, k), f.ty, depth + 1)
        vr.name & (if parts.len > 0: "(" & parts.join(", ") & ")" else: "")
  of tyPtr:
    let a = ld[uint64](p)
    if a == 0: "NULL" else: "0x" & toHex(a, 12).strip(chars = {'0'}, trailing = false)
  of tyOwn:
    let o = ld[pointer](p)
    if o == nil: "own(NULL)" else: "own(" & fmtVal(o, t.elem, depth + 1) & ")"
  of tyClosure: "<closure>"
  of tyFn:
    let a = ld[uint64](p)
    if a in cbByCode: "<fn " & cbByCode[a] & ">" else: "<fn 0x" & toHex(a, 12).strip(chars = {'0'}, trailing = false) & ">"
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
    for (n, a, ty) in f.names:
      if ty != nil and not n.startsWith("tx_"):
        fi.locals.add (n, ty.name, fmtVal(a, ty))
    result.add fi

type ReplFrame* = ref object
  frame: Frame
  top: uint                       ## the REPL's variables live at the bottom of the stack, up to here

proc newReplFrame*(): ReplFrame = ReplFrame(frame: Frame())

proc dbgHandle*(i: int): ReplFrame =
  ## The i-th frame (0 = innermost) as something an expression can be evaluated in.
  ReplFrame(frame: S.stack[S.stack.high - i])

proc dbgLocalTypes*(i: int): seq[tuple[name: string, ty: Ty]] =
  ## The variables of frame i with their types, for the checker to resolve names against.
  let f = S.stack[S.stack.high - i]
  for (n, _, ty) in f.names:
    if ty != nil and not n.startsWith("tx_"): result.add (n, ty)

proc newSession(prog: IProgram, args: seq[string]): Session =
  result = Session(prog: prog, args: args)
  for fn in prog.funcs: result.funcs[fn.name] = fn
  for cl in prog.closures: result.cloLay.add closureLayout(cl.captures)
  for g in prog.globals: result.globals[g.name] = c_calloc(1, csize_t(max(sizeOfT(g.ty), 8)))

proc runReplIn*(rf: ReplFrame, prog: IProgram, show = ""): tuple[ok: bool, shown: string] =
  ## Run `repl_input` inside the frame `rf` of the running program (the debugger's `print`), keeping the session: the
  ## new program's functions are added, and an expression that makes a closure is refused (closure numbers would clash).
  if prog.closures.len != S.prog.closures.len:
    stderr.writeLine "texel: while debugging, an expression cannot create a closure"
    return (false, "")
  for fn in prog.funcs:           # the running program keeps its own functions (their source positions are the user's)
    if fn.name == "repl_input" or fn.name notin S.funcs: S.funcs[fn.name] = fn
  let f = rf.frame
  let nm = f.names.len
  let sp0 = sp
  result = (true, "")
  try:
    discard execBody(f, S.funcs["repl_input"].body)
    flushOut()
    if show.len > 0:                       # the value of the variable the caller made, as the debugger shows values
      for k in countdown(f.names.high, 0):
        if f.names[k].name == show and f.names[k].ty != nil:
          result.shown = fmtVal(f.names[k].a, f.names[k].ty)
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
  sp = sp0

proc runRepl*(rf: ReplFrame, prog: IProgram, dbg: Debugger = nil): bool =
  ## Run the body of `repl_input` in the session's frame. False when it aborted (the frame is put back).
  initStack()
  if rf.top == 0: rf.top = stkBase
  S = newSession(prog, @["repl"])
  S.dbg = dbg
  let f = rf.frame
  f.fnName = "repl_input"
  S.stack.add f
  let nm = f.names.len
  sp = rf.top
  try:
    discard execBody(f, S.funcs["repl_input"].body)
    flushOut()
    rf.top = sp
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
  sp = rf.top
  false

proc runMain*(prog: IProgram, args: seq[string], leakcheck = false, capture = false, dbg: Debugger = nil): tuple[code: int, output: string] =
  ## Run `main`. Output goes to stdout (or into `output` when `capture`); aborts print the same
  ## `texel: message at file:line` as the compiled program and give exit status 101. A nested run (a macro while the
  ## program is being debugged) continues above the stack of the run it interrupts.
  initStack()
  let sp0 = sp
  let startBlocks = liveBlocks
  let outer = S                    # a macro run while a program is being debugged must not replace its session
  S = newSession(prog, args)
  S.capture = capture
  S.dbg = dbg
  var code = 0
  try:
    if "main" notin S.funcs: raise newException(ValueError, "this program has no `main`")
    let mn = S.funcs["main"]
    let dst = push(16, 16, mn.loc)
    invoke(mn, [], dst)
    if mn.ret.kind == tyInt: code = int(wi(loadW(dst, mn.ret)))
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
  sp = sp0
  S = outer
