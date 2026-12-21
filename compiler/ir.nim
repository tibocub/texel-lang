## The texel core IR: what the front end produces and every backend consumes.
##
## RULES (this is what keeps backends interchangeable):
##   * This module imports nothing from the parser or the AST, and no backend
##     is imported here. Backends import `ir` and `diag` only.
##   * Everything is already lowered: no expression-valued `if`, no blocks as
##     values. Expressions are pure trees plus calls; statements do the sequencing.
##   * Semantics are defined HERE, once. A backend must reproduce them exactly
##     (the same test programs run on every backend, see tests/):
##       - integer types have exactly the stated width; `+ - * / %` on SIGNED types
##         abort on overflow, and every integer division/modulo aborts on a zero
##         divisor; on UNSIGNED types `+ - *` wrap (as in C).
##       - `opWAdd opWSub opWMul` always wrap (two's complement); `opSAdd opSSub opSMul` clamp to the type's range.
##       - shifts abort if the count is negative or >= the width; a signed `<<`
##         aborts if the value is negative or the result does not fit; a signed `>>`
##         is arithmetic; the count may be any integer type.
##       - integer casts wrap (two's complement); float -> integer aborts on NaN or
##         when the truncated value does not fit; integer -> float rounds to nearest.
##       - conditions are always `bool`; `opLAnd`/`opLOr` short-circuit.
##       - aborting prints `texel: <what> at <file>:<line>` to stderr and exits with
##         status 101; stdout written so far is kept.
##       - evaluation order is LEFT TO RIGHT for operands and call arguments (C
##         leaves it unspecified, so the front end moves operands into temporaries
##         when two of them contain calls; a backend may therefore evaluate an
##         expression in any order). Which of two aborting operations in one
##         expression fires first is NOT defined.
##       - a struct is a value: assignment, argument passing and return copy it.
##       - a class is a reference to a counted heap object. A value of a counted type
##         (a class, or a struct holding one: `needsRc`) is BORROWED (a variable, a
##         field) or OWNED (`IExpr.owned`: a call result, `ieNew`, `ieRetain`). Whoever
##         receives an owned value must store it or `isRelease` it; a variable is
##         initialised from an owned value, so the front end inserts `ieRetain` where
##         it copies a borrowed one. Function parameters are borrowed. The front end
##         releases every counted local at scope end, `return`, `break` and `continue`,
##         so a backend only executes `ieRetain`/`isRelease` faithfully: the same program
##         therefore destroys the same objects at the same points on every backend.
##         `ieNullCheck` aborts with "null reference". An object's destructor releases
##         its counted fields; freeing a long chain must not recurse.
##       - pointers: `ieDeref`, `ieIndex` and `ieField` through a pointer are
##         UNCHECKED (the program is in `unsafe`); `alloc` returns zeroed memory
##         (`alloc(T, 0)` is a valid pointer) and aborts with "out of memory" when
##         the memory, or `count * sizeof(T)`, cannot be had.
##   * Anything platform dependent (pointer width, C's `int`) is named in `Target`
##     or lives in the `c` namespace; the IR never guesses.

import std/strutils

type
  Target* = object
    ptrBits*: int      ## width of size_t and pointers
    llp64*: bool       ## C's `long` is 32 bits although pointers are 64 (Windows)

  TyKind* = enum tyVoid, tyBool, tyInt, tyFloat, tyStr, tyStruct, tyPtr, tyFn, tyClass, tyArray, tyEnum, tyClosure, tyWeak, tyOwn
  Field* = tuple[name: string, ty: Ty]
  Variant* = tuple[name: string, fields: seq[Field], voids: seq[bool]]
    ## `fields` holds only what is stored; `voids` has one entry per DECLARED field (true = type void)
  Ty* = ref object
    kind*: TyKind
    bits*: int         ## tyInt: 8/16/32/64; tyFloat: 32/64
    signed*: bool
    sizeT*: bool       ## spelled `size_t`; bits = Target.ptrBits
    sname*: string     ## tyStruct, tyClass, tyEnum: the type's name (a C identifier)
    shown*: string     ## how error messages spell it, when that differs from `sname` (`Result[int, str]`)
    variants*: seq[Variant] ## tyEnum: in declaration order; a field of type void is not stored
    gname*: string     ## an instance of a generic type: the generic's name (`Result`) ...
    targs*: seq[Ty]    ## ... and its type arguments
    fields*: seq[Field] ## tyStruct, in declaration order (a value type: copied on assignment)
    elem*: Ty          ## tyPtr: the pointee (tVoid for `void*`)
    origin*: Ty        ## tyPtr to void: the element type of the typed pointer it was converted from (the interpreter lends
                       ## that memory to C and must know what it holds); ignored by `==`
    cname*: string     ## tyInt: C's spelling for a `c.*` type ("unsigned long"); tyStruct: the
                       ## spelling of an imported C type ("struct tm", "FILE"); tyFn: the exact C
                       ## spelling (typedef name or `int (*)(const void *)`), which keeps C's `const`s
                       ## and is ignored when comparing; tyPtr: an exact spelling used when casting for a
                       ## C call (never compared); "" for texel's own
    opaque*: bool      ## tyStruct from C whose fields texel does not know
    nullable*: bool    ## tyClass: may be NULL (`T?`)
    base*: Ty          ## tyClass, nullable form: the plain class, which owns the field list
    super*: Ty         ## tyClass, plain form: the class it inherits from (its fields come first, embedded as `tx_base`)
    iface*: bool       ## tyClass: an interface (no fields, never instantiated; a value is a pointer to some object that conforms)
    ifaces*: seq[Ty]   ## tyClass: the interfaces this class lists after `<` (its subclasses conform too)
    params*: seq[Ty]   ## tyFn: a pointer to a function with these parameters ...
    ret*: Ty           ## ... and this result
    variadic*: bool    ## tyFn: C's `...`
    pspell*: seq[string] ## tyFn from C: exact spelling of each pointer parameter that contains `const`, else ""

  Loc* = object
    file*: string
    line*: int
    lo*, hi*: int      ## the source span (offsets into the whole program text); 0, 0 when made up

  Op* = enum
    opAdd, opSub, opMul, opDiv, opMod,
    opWAdd, opWSub, opWMul,
    opSAdd, opSSub, opSMul,       ## saturating: the result stops at the type's minimum or maximum
    opShl, opShr, opAnd, opOr, opXor,
    opEq, opNe, opLt, opLe, opGt, opGe,
    opLAnd, opLOr
  UnOp* = enum uoNeg, uoNot, uoBitNot
  Builtin* = enum
    bWriteStr      ## (str)
    bWriteInt      ## (int64)  decimal
    bWriteUint     ## (uint64) decimal
    bWriteFloat    ## (double); ival = digits after the point, or -1 for shortest `%g`
    bWriteBool     ## (bool)    "true" / "false"
    bNewline
    bStrEq         ## (str, str) -> bool, same bytes
    bStrLen        ## (str) -> size_t
    bStrAt         ## (str, int64) -> uint8_t; aborts "index out of bounds" unless 0 <= i < len
    bStrCat        ## (str, str) -> str, a new owned string
    bStrCmp        ## (str, str) -> int32_t: <0, 0 or >0, comparing the bytes (as memcmp does), then the lengths
    bStrSlice      ## (str, int64 lo, int64 hi) -> str: a new owned copy of bytes lo..hi; aborts unless 0 <= lo <= hi <= len
    bStrFrom       ## (uint8_t*, size_t n) -> str: a new owned copy of n bytes (unsafe: the pointer must be valid)
    bArrLen        ## (array) -> size_t
    bArrPtr        ## (array) -> T*: the elements, valid until the array grows or dies (NULL when empty)
    bStrCStr       ## (str) -> c.char*: the NUL-terminated bytes, valid while the str lives
    bArgCount      ## () -> int32_t: the number of command-line arguments, program name included
    bArg           ## (int32_t) -> str: argument i (a view of the process's own memory); aborts when out of range
    bHash          ## (integer, bool or str) -> uint64_t: a well mixed hash, equal values hash equal
    bPanic         ## (sval = message) abort with `texel: message at file:line`, exit 101
    bWeakNew       ## (class or class?) -> weak[T]: a weak reference (owned: carries one weak count)
    bWeakGet       ## (weak[T]) -> T?: a new strong reference, or NULL if the object is gone (owned)
    bArrPush       ## (array, owned element): appends, moving the element in
    bArrPop        ## (array) -> owned element; aborts "pop from an empty array"
    bAlloc         ## (count: size_t) -> T*; aborts if count * sizeof(T) overflows or memory runs out
    bFree          ## (T*)

  ExprKind* = enum
    ieNone         ## the void value (statement-only constructs)
    ieInt, ieFloat, ieBool, ieStr, ieVar, ieUnary, ieBinary, ieCast, ieCall,
    ieBuiltin, ieSelect,
    ieInterp       ## args = void write calls (bWrite*), run in order; yields a new owned str
    ieArrayLit     ## [args...]: a new owned array of ty, elements moved in (an empty one has no args)
    ieArrAt        ## args[0][args[1]] (int64 index): an lvalue; aborts "index out of bounds"
    ieVariantNew   ## a new value of enum ty: variant number ival, args = its stored fields (moved in)
    ieTagOf        ## args[0] is an enum value; yields its variant number as int32_t
    ieVarField     ## field sval of variant ival of the enum value args[0] (unchecked: test the tag first)
    ieClosure      ## a new owned closure: ival = closure id (see IProgram.closures), args = captured values (moved in)
    ieCallClosure  ## args[0](args[1..]) where args[0] is a closure VARIABLE (it is used twice)
    ieEnvField     ## inside a lambda body: captured value number ival of its own closure (borrowed)
    ieField        ## args[0] . sval        (args[0] is a struct value, or a deref)
    ieStructLit    ## ty{ args... } in field order; a nil entry (C structs only) leaves the field zero
    ieAddr         ## &args[0]  (args[0] is an lvalue)
    ieDeref        ## *args[0]  unchecked; the program must not pass NULL or a dangling pointer
    ieIndex        ## args[0][args[1]]  unchecked pointer indexing; any integer index type
    ieNull         ## NULL as a pointer of type ty
    ieSizeof       ## sizeof(tyArg) as size_t
    ieCCall        ## call of a C function: sval = its C name, args; declared by an included header
    ieCallPtr      ## call through a function pointer: args[0] is the pointer, the rest are arguments
    ieFnRef        ## a texel function as a value: sval = function name; ty is tyFn
    ieRetain       ## args[0] is a needsRc value: count one more reference to it, yield it
    ieNew          ## allocate a class instance of type ty: args = every field value, in order, each
                   ## moved in (the object owns them); the result is owned (count 1)
    ieNullCheck    ## args[0] is a nullable class value: abort "null reference" if NULL, else yield it
    ieCStr         ## a C string literal: sval = bytes; ty is c.char*
    ieCVar         ## a global variable declared by an included header: sval = its C name
    ieBox          ## args[0] is a value: move it into a new heap block; yields an owned `own[T]`
    ieTake         ## args[0] is an `own[T]` variable: yield its pointer (owned) and leave NULL in the variable
    ieIsA          ## args[0] is a class value: does it (non-NULL) belong to class or interface tyArg? yields bool
    ieDowncast     ## args[0] seen as class ty (tyArg is the plain target): aborts unless it is one, or NULL if ty is nullable

  IExpr* = ref object
    kind*: ExprKind
    ty*: Ty
    loc*: Loc
    ival*: int64       ## ieInt (bit pattern for unsigned), ieBool, bWriteFloat digits
    fval*: float64
    sval*: string      ## ieStr bytes; ieVar / ieCall name
    op*: Op
    uop*: UnOp
    builtin*: Builtin
    tyArg*: Ty         ## ieSizeof
    args*: seq[IExpr]  ## operands; ieSelect = [cond, then, else]
    owned*: bool       ## lowering only: the value carries one reference the consumer must take
    vcls*: string      ## ieCall of a method: the static class of args[0]; the call is virtual if a subclass overrides it
    vname*: string     ## ... and the method's name
    at*: int           ## lowering only: statements emitted so far + 1 when this operand was lowered (0: unknown)

  StmtKind* = enum
    isVar          ## declare `name: ty`; a = initializer (nil: declared, assigned later)
    isAssign       ## a = b            (a is an lvalue: ieVar, ieField, ieDeref, ieIndex)
    isIf           ## if a then body else els
    isWhile        ## while a do body
    isForRange     ## name over [a, b) or [a, b] when inclusive; body
    isBreak, isContinue
    isReturn       ## a may be nil
    isExpr         ## evaluate a for its effects
    isRelease      ## a is a value of a needsRc type; release the references it owns
    isBlock        ## body in its own scope

  IStmt* = ref object
    kind*: StmtKind
    loc*: Loc
    name*: string
    ty*: Ty
    a*, b*: IExpr
    inclusive*: bool
    body*, els*: seq[IStmt]

  Param* = tuple[name: string, ty: Ty]
  IFunc* = ref object
    name*: string
    env*: int          ## a lambda body: the closure id whose environment its first parameter `tx_env` is; 0 otherwise
    cname*: string     ## an exported function: its public C symbol (name is then only a label)
    params*: seq[Param]
    ret*: Ty
    body*: seq[IStmt]
    loc*: Loc
    abstract*: bool    ## an interface method: a signature only; calls go through the dispatcher

  IClosure* = ref object
    lambda*: string        ## the IFunc that runs it
    captures*: seq[Field]  ## values copied into its environment when it is created
    params*: seq[Param]    ## what a call passes (after the environment)
    ret*: Ty

  IProgram* = ref object
    file*: string
    target*: Target
    structs*: seq[Ty]  ## struct types in dependency order (a struct only holds earlier ones)
    ifaces*: seq[Ty]   ## the interfaces of the program (they have no C type of their own)
    includes*: seq[tuple[name: string, quoted: bool]]  ## C headers to include, in order
    funcs*: seq[IFunc]
    closures*: seq[IClosure]  ## closure id n is closures[n - 1]
    globals*: seq[tuple[name: string, ty: Ty]]  ## top-level `var`s: static storage, zero at start, set by `__init_globals`

let
  tVoid* = Ty(kind: tyVoid)
  tBool* = Ty(kind: tyBool)
  tStr* = Ty(kind: tyStr)
  tF64* = Ty(kind: tyFloat, bits: 64)
  tF32* = Ty(kind: tyFloat, bits: 32)

proc intTy*(bits: int, signed: bool): Ty = Ty(kind: tyInt, bits: bits, signed: signed)
proc sizeTy*(t: Target): Ty = Ty(kind: tyInt, bits: t.ptrBits, signed: false, sizeT: true)

proc `==`*(a, b: Ty): bool =
  if a.isNil or b.isNil: return a.isNil and b.isNil
  if a.kind != b.kind: return false
  case a.kind
  of tyStruct: a.sname == b.sname and a.cname == b.cname
  of tyEnum: a.sname == b.sname
  of tyClass: a.sname == b.sname and a.nullable == b.nullable
  of tyPtr, tyArray, tyWeak, tyOwn: a.elem == b.elem
  of tyClosure:
    if a.params.len != b.params.len or not (a.ret == b.ret): return false
    for i in 0 ..< a.params.len:
      if not (a.params[i] == b.params[i]): return false
    true
  of tyFn:
    if a.params.len != b.params.len or a.variadic != b.variadic or not (a.ret == b.ret): return false
    for i in 0 ..< a.params.len:
      if not (a.params[i] == b.params[i]): return false
    true
  else: a.bits == b.bits and a.signed == b.signed and a.sizeT == b.sizeT and a.cname == b.cname

proc name*(t: Ty): string =
  case t.kind
  of tyVoid: "void"
  of tyBool: "bool"
  of tyStr: "str"
  of tyFloat: (if t.bits == 64: "double" else: "float")
  of tyStruct: (if t.cname.len > 0: "c." & t.sname else: t.sname)
  of tyClass: t.sname & (if t.nullable: "?" else: "")
  of tyPtr: t.elem.name & "*"
  of tyEnum: (if t.shown.len > 0: t.shown else: t.sname)
  of tyArray: "array[" & t.elem.name & "]"
  of tyWeak: "weak[" & t.elem.name & "]"
  of tyOwn: "own[" & t.elem.name & "]"
  of tyClosure:
    var ps: seq[string]
    for p in t.params: ps.add p.name
    "fn(" & ps.join(", ") & ")" & (if t.ret.kind == tyVoid: "" else: ": " & t.ret.name)
  of tyFn:
    var ps: seq[string]
    for p in t.params: ps.add p.name
    if t.variadic: ps.add "..."
    "fnptr(" & ps.join(", ") & "): " & t.ret.name
  of tyInt:
    if t.cname.len > 0:
      "c." & (case t.cname
        of "signed char": "schar"
        of "unsigned char": "uchar"
        of "unsigned short": "ushort"
        of "unsigned int": "uint"
        of "unsigned long": "ulong"
        of "long long": "longlong"
        of "unsigned long long": "ulonglong"
        else: t.cname)
    elif t.sizeT: "size_t"
    else: (if t.signed: "int" else: "uint") & $t.bits & "_t"

proc ptrTo*(t: Ty): Ty = Ty(kind: tyPtr, elem: t)
proc isInt*(t: Ty): bool = t.kind == tyInt
proc isPtr*(t: Ty): bool = t.kind == tyPtr
proc plainClass*(t: Ty): Ty = (if t.kind == tyClass and not t.base.isNil: t.base else: t)

proc fieldList*(t: Ty): seq[Field] =
  ## Fields of a struct or class, inherited ones first (the nullable form `T?` has none of its own).
  let p = plainClass(t)
  if p.kind == tyClass and not p.super.isNil: fieldList(p.super) & p.fields else: p.fields

proc isIface*(t: Ty): bool = t.kind == tyClass and plainClass(t).iface

proc ifaceOf*(i, want: Ty): bool =
  ## Is interface `i` the interface `want`, or does it extend it (`interface J < I`), at any depth?
  if i.sname == want.sname: return true
  for p in i.ifaces:
    if ifaceOf(p, want): return true
  false

proc ifaceClosure*(t: Ty): seq[Ty] =
  ## Every interface a class (through its base classes) or an interface lists, parents of parents included, each once.
  var cur = plainClass(t)
  proc add(i: Ty, acc: var seq[Ty]) =
    for have in acc:
      if have.sname == i.sname: return
    acc.add i
    for p in i.ifaces: add(p, acc)
  while not cur.isNil:
    for i in cur.ifaces: add(i, result)
    if cur.iface: break
    cur = cur.super

proc isSubclass*(a, b: Ty): bool =
  ## Is class `a` the same class as `b`, derived from it, or (when `b` is an interface) conforming
  ## to it, directly or through a base class? Nullability is ignored.
  var cur = plainClass(a)
  let want = plainClass(b)
  while not cur.isNil:
    if cur.sname == want.sname: return true
    if want.iface:
      for i in cur.ifaces:
        if ifaceOf(i, want): return true
    cur = cur.super
  false

proc commonClass*(a, b: Ty): Ty =
  ## The nearest class both derive from, or nil.
  var cur = plainClass(a)
  while not cur.isNil:
    if isSubclass(b, cur): return cur
    cur = cur.super
  nil

proc nullableOf*(t: Ty, flag: bool): Ty =
  ## `T?` for a class `T` (flag = true), or `T` again from either form (flag = false).
  let plain = if t.base.isNil: t else: t.base
  if not flag: return plain
  Ty(kind: tyClass, sname: plain.sname, nullable: true, base: plain)

proc needsRc*(t: Ty): bool =
  ## Does a value of this type own counted references (so copying it retains and dropping it
  ## releases)? Classes do; so does a texel struct holding one, at any depth. A `str` does too:
  ## it may own a heap buffer (a literal owns nothing).
  case t.kind
  of tyClass, tyStr, tyArray, tyClosure, tyWeak, tyOwn: true
  of tyEnum:
    for v in t.variants:
      for (_, ft) in v.fields:
        if needsRc(ft): return true
    false
  of tyStruct:
    if t.cname.len > 0: return false
    for (_, ft) in t.fields:
      if needsRc(ft): return true
    false
  else: false
proc movesOnly*(t: Ty): bool =
  ## Can a value of this type not be copied, because it holds an `own[T]` (itself, or in an enum variant)?
  case t.kind
  of tyOwn: true
  of tyEnum:
    for v in t.variants:
      for (_, ft) in v.fields:
        if movesOnly(ft): return true
    false
  of tyStruct:
    if t.cname.len > 0: return false
    for (_, ft) in t.fields:
      if movesOnly(ft): return true
    false
  else: false

proc isPlainEnum*(t: Ty): bool =
  ## An enum no variant of which stores anything: it is a bare integer in C.
  if t.kind != tyEnum: return false
  for v in t.variants:
    if v.fields.len > 0: return false
  true
proc isFloat*(t: Ty): bool = t.kind == tyFloat
proc isNumeric*(t: Ty): bool = t.kind in {tyInt, tyFloat}

# ----------------------------------------------------------------- builders

proc voidExpr*(): IExpr = IExpr(kind: ieNone, ty: tVoid)
proc intLit*(ty: Ty, v: int64, loc: Loc): IExpr = IExpr(kind: ieInt, ty: ty, ival: v, loc: loc)
proc floatLit*(ty: Ty, v: float64, loc: Loc): IExpr = IExpr(kind: ieFloat, ty: ty, fval: v, loc: loc)
proc boolLit*(v: bool, loc: Loc): IExpr = IExpr(kind: ieBool, ty: tBool, ival: ord(v), loc: loc)
proc strLit*(s: string, loc: Loc): IExpr = IExpr(kind: ieStr, ty: tStr, sval: s, loc: loc)
proc varRef*(name: string, ty: Ty, loc: Loc): IExpr = IExpr(kind: ieVar, ty: ty, sval: name, loc: loc)
proc binary*(op: Op, ty: Ty, a, b: IExpr, loc: Loc): IExpr =
  IExpr(kind: ieBinary, ty: ty, op: op, args: @[a, b], loc: loc)
proc unary*(op: UnOp, ty: Ty, a: IExpr, loc: Loc): IExpr =
  IExpr(kind: ieUnary, ty: ty, uop: op, args: @[a], loc: loc)
proc castTo*(ty: Ty, a: IExpr, loc: Loc): IExpr =
  var t = ty
  if ty.kind == tyPtr and ty.elem.kind == tyVoid and a.ty.kind == tyPtr:
    t = Ty()
    t[] = ty[]
    t.origin = (if a.ty.elem.kind == tyVoid: a.ty.origin else: a.ty.elem)
  IExpr(kind: ieCast, ty: t, args: @[a], loc: loc)
proc call*(name: string, ty: Ty, args: seq[IExpr], loc: Loc): IExpr =
  IExpr(kind: ieCall, ty: ty, sval: name, args: args, loc: loc)
proc builtinCall*(b: Builtin, args: seq[IExpr], loc: Loc, ival = 0'i64): IExpr =
  IExpr(kind: ieBuiltin, ty: tVoid, builtin: b, args: args, loc: loc, ival: ival)
proc select*(ty: Ty, c, a, b: IExpr, loc: Loc): IExpr =
  IExpr(kind: ieSelect, ty: ty, args: @[c, a, b], loc: loc)

proc field*(obj: IExpr, name: string, ty: Ty, loc: Loc): IExpr =
  IExpr(kind: ieField, ty: ty, sval: name, args: @[obj], loc: loc)
proc structLit*(ty: Ty, vals: seq[IExpr], loc: Loc): IExpr = IExpr(kind: ieStructLit, ty: ty, args: vals, loc: loc)
proc addrOf*(a: IExpr, loc: Loc): IExpr = IExpr(kind: ieAddr, ty: ptrTo(a.ty), args: @[a], loc: loc)
proc deref*(p: IExpr, loc: Loc): IExpr = IExpr(kind: ieDeref, ty: p.ty.elem, args: @[p], loc: loc)
proc indexPtr*(p, i: IExpr, loc: Loc): IExpr = IExpr(kind: ieIndex, ty: p.ty.elem, args: @[p, i], loc: loc)
proc cCall*(name: string, ty: Ty, args: seq[IExpr], loc: Loc, nfixed = -1): IExpr =
  ## nfixed: for a variadic C function, how many arguments are declared (the interpreter's libffi needs it); else -1
  IExpr(kind: ieCCall, ty: ty, sval: name, args: args, ival: nfixed, loc: loc)
proc nullLit*(ty: Ty, loc: Loc): IExpr = IExpr(kind: ieNull, ty: ty, loc: loc)
proc sizeOfTy*(t: Ty, size: Ty, loc: Loc): IExpr = IExpr(kind: ieSizeof, ty: size, tyArg: t, loc: loc)

proc stmt*(kind: StmtKind, loc: Loc, name = "", ty: Ty = nil, a: IExpr = nil, b: IExpr = nil,
           body: seq[IStmt] = @[], els: seq[IStmt] = @[], inclusive = false): IStmt =
  IStmt(kind: kind, loc: loc, name: name, ty: ty, a: a, b: b, body: body, els: els,
        inclusive: inclusive)

# ------------------------------------------------------------------- dumping

proc show*(e: IExpr): string =
  if e.isNil: return "_"
  case e.kind
  of ieNone: "void"
  of ieInt: (if e.ty.signed: $e.ival else: $cast[uint64](e.ival)) & ":" & e.ty.name
  of ieFloat: $e.fval & ":" & e.ty.name
  of ieBool: (if e.ival != 0: "true" else: "false")
  of ieStr: "\"" & e.sval & "\""
  of ieVar: e.sval
  of ieUnary: "(" & $e.uop & " " & show(e.args[0]) & ")"
  of ieBinary: "(" & show(e.args[0]) & " " & $e.op & " " & show(e.args[1]) & ")"
  of ieCast: "(" & e.ty.name & ")" & show(e.args[0])
  of ieSelect: "(" & show(e.args[0]) & " ? " & show(e.args[1]) & " : " & show(e.args[2]) & ")"
  of ieField: show(e.args[0]) & "." & e.sval
  of ieStructLit:
    var parts: seq[string]
    for a in e.args: parts.add (if a.isNil: "0" else: show(a))
    e.ty.name & "{" & parts.join(", ") & "}"
  of ieAddr: "&" & show(e.args[0])
  of ieDeref: "*" & show(e.args[0])
  of ieIndex: show(e.args[0]) & "[" & show(e.args[1]) & "]"
  of ieNull: "NULL"
  of ieCCall, ieCallPtr:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    (if e.kind == ieCCall: "c:" & e.sval & "(" & parts.join(", ") & ")"
     else: "(*" & parts[0] & ")(" & parts[1 .. ^1].join(", ") & ")")
  of ieFnRef: "&" & e.sval
  of ieCStr: "c\"" & e.sval & "\""
  of ieRetain: "retain(" & show(e.args[0]) & ")"
  of ieNew:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    "new " & e.ty.sname & "(" & parts.join(", ") & ")"
  of ieNullCheck: "nonnull(" & show(e.args[0]) & ")"
  of ieIsA: "(" & show(e.args[0]) & " is " & e.tyArg.name & ")"
  of ieDowncast: "(" & e.ty.name & ")downcast " & show(e.args[0])
  of ieArrayLit:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    "[" & parts.join(", ") & "]"
  of ieArrAt: show(e.args[0]) & "[" & show(e.args[1]) & "]"
  of ieClosure:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    "closure#" & $e.ival & "(" & parts.join(", ") & ")"
  of ieCallClosure:
    var parts: seq[string]
    for a in e.args[1 .. ^1]: parts.add show(a)
    show(e.args[0]) & ".call(" & parts.join(", ") & ")"
  of ieEnvField: "env#" & $e.ival
  of ieVariantNew:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    e.ty.name & "." & e.ty.variants[int(e.ival)].name & "(" & parts.join(", ") & ")"
  of ieTagOf: "tag(" & show(e.args[0]) & ")"
  of ieVarField: show(e.args[0]) & "." & e.args[0].ty.variants[int(e.ival)].name & "::" & e.sval
  of ieInterp:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    "interp(" & parts.join("; ") & ")"
  of ieCVar: "c:" & e.sval
  of ieBox: "box(" & show(e.args[0]) & ")"
  of ieTake: "take(" & show(e.args[0]) & ")"
  of ieSizeof: "sizeof(" & e.tyArg.name & ")"
  of ieCall, ieBuiltin:
    var parts: seq[string]
    for a in e.args: parts.add show(a)
    (if e.kind == ieCall: e.sval else: $e.builtin) & "(" & parts.join(", ") & ")"

proc showStmts(s: seq[IStmt], ind: string, o: var string)
proc showStmt(s: IStmt, ind: string, o: var string) =
  case s.kind
  of isVar: o.add ind & "var " & s.name & ": " & s.ty.name & (if s.a.isNil: "" else: " = " & show(s.a)) & "\n"
  of isAssign: o.add ind & show(s.a) & " = " & show(s.b) & "\n"
  of isIf:
    o.add ind & "if " & show(s.a) & "\n"
    showStmts(s.body, ind & "  ", o)
    if s.els.len > 0:
      o.add ind & "else\n"
      showStmts(s.els, ind & "  ", o)
  of isWhile:
    o.add ind & "while " & show(s.a) & "\n"
    showStmts(s.body, ind & "  ", o)
  of isForRange:
    o.add ind & "for " & s.name & ": " & s.ty.name & " in " & show(s.a) &
          (if s.inclusive: " ..= " else: " .. ") & show(s.b) & "\n"
    showStmts(s.body, ind & "  ", o)
  of isBreak: o.add ind & "break\n"
  of isContinue: o.add ind & "continue\n"
  of isReturn: o.add ind & "return " & show(s.a) & "\n"
  of isExpr: o.add ind & show(s.a) & "\n"
  of isRelease: o.add ind & "release " & show(s.a) & "\n"
  of isBlock:
    o.add ind & "block\n"
    showStmts(s.body, ind & "  ", o)

proc showStmts(s: seq[IStmt], ind: string, o: var string) =
  for x in s:
    if x.isNil: o.add ind & "<NIL STMT>\n" else: showStmt(x, ind, o)

proc dump*(p: IProgram): string =
  for i in p.includes: result.add "include " & i.name & "\n"
  for s in p.structs:
    var fs: seq[string]
    for (n, t) in s.fields: fs.add n & ": " & t.name
    result.add "struct " & s.sname & " { " & fs.join(", ") & " }\n"
  for f in p.funcs:
    var ps: seq[string]
    for (n, t) in f.params: ps.add n & ": " & t.name
    result.add "fn " & f.name & "(" & ps.join(", ") & "): " & f.ret.name & "\n"
    showStmts(f.body, "  ", result)

