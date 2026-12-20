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
##       - `opWAdd opWSub opWMul` always wrap (two's complement).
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

  TyKind* = enum tyVoid, tyBool, tyInt, tyFloat, tyStr, tyStruct, tyPtr
  Field* = tuple[name: string, ty: Ty]
  Ty* = ref object
    kind*: TyKind
    bits*: int         ## tyInt: 8/16/32/64; tyFloat: 32/64
    signed*: bool
    sizeT*: bool       ## spelled `size_t`; bits = Target.ptrBits
    sname*: string     ## tyStruct: the type's name
    fields*: seq[Field] ## tyStruct, in declaration order (a value type: copied on assignment)
    elem*: Ty          ## tyPtr: the pointee (tVoid for `void*`)

  Loc* = object
    file*: string
    line*: int

  Op* = enum
    opAdd, opSub, opMul, opDiv, opMod,
    opWAdd, opWSub, opWMul,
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
    bAlloc         ## (count: size_t) -> T*; aborts if count * sizeof(T) overflows or memory runs out
    bFree          ## (T*)

  ExprKind* = enum
    ieNone         ## the void value (statement-only constructs)
    ieInt, ieFloat, ieBool, ieStr, ieVar, ieUnary, ieBinary, ieCast, ieCall,
    ieBuiltin, ieSelect,
    ieField        ## args[0] . sval        (args[0] is a struct value, or a deref)
    ieStructLit    ## ty{ args... } in field order, every field present
    ieAddr         ## &args[0]  (args[0] is an lvalue)
    ieDeref        ## *args[0]  unchecked; the program must not pass NULL or a dangling pointer
    ieIndex        ## args[0][args[1]]  unchecked pointer indexing; any integer index type
    ieNull         ## NULL as a pointer of type ty
    ieSizeof       ## sizeof(tyArg) as size_t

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

  StmtKind* = enum
    isVar          ## declare `name: ty`; a = initializer (nil: declared, assigned later)
    isAssign       ## a = b            (a is an lvalue: ieVar, ieField, ieDeref, ieIndex)
    isIf           ## if a then body else els
    isWhile        ## while a do body
    isForRange     ## name over [a, b) or [a, b] when inclusive; body
    isBreak, isContinue
    isReturn       ## a may be nil
    isExpr         ## evaluate a for its effects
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
    params*: seq[Param]
    ret*: Ty
    body*: seq[IStmt]
    loc*: Loc

  IProgram* = ref object
    file*: string
    target*: Target
    structs*: seq[Ty]  ## struct types in dependency order (a struct only holds earlier ones)
    funcs*: seq[IFunc]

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
  of tyStruct: a.sname == b.sname
  of tyPtr: a.elem == b.elem
  else: a.bits == b.bits and a.signed == b.signed and a.sizeT == b.sizeT

proc name*(t: Ty): string =
  case t.kind
  of tyVoid: "void"
  of tyBool: "bool"
  of tyStr: "str"
  of tyFloat: (if t.bits == 64: "double" else: "float")
  of tyStruct: t.sname
  of tyPtr: t.elem.name & "*"
  of tyInt:
    if t.sizeT: "size_t"
    else: (if t.signed: "int" else: "uint") & $t.bits & "_t"

proc ptrTo*(t: Ty): Ty = Ty(kind: tyPtr, elem: t)
proc isInt*(t: Ty): bool = t.kind == tyInt
proc isPtr*(t: Ty): bool = t.kind == tyPtr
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
proc castTo*(ty: Ty, a: IExpr, loc: Loc): IExpr = IExpr(kind: ieCast, ty: ty, args: @[a], loc: loc)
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
    for a in e.args: parts.add show(a)
    e.ty.name & "{" & parts.join(", ") & "}"
  of ieAddr: "&" & show(e.args[0])
  of ieDeref: "*" & show(e.args[0])
  of ieIndex: show(e.args[0]) & "[" & show(e.args[1]) & "]"
  of ieNull: "NULL"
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
  of isBlock:
    o.add ind & "block\n"
    showStmts(s.body, ind & "  ", o)

proc showStmts(s: seq[IStmt], ind: string, o: var string) =
  for x in s: showStmt(x, ind, o)

proc dump*(p: IProgram): string =
  for s in p.structs:
    var fs: seq[string]
    for (n, t) in s.fields: fs.add n & ": " & t.name
    result.add "struct " & s.sname & " { " & fs.join(", ") & " }\n"
  for f in p.funcs:
    var ps: seq[string]
    for (n, t) in f.params: ps.add n & ": " & t.name
    result.add "fn " & f.name & "(" & ps.join(", ") & "): " & f.ret.name & "\n"
    showStmts(f.body, "  ", result)

