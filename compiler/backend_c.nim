## C backend: IR -> C11 source. Imports `ir` only; it knows nothing about the
## parser or the AST, so another backend (C++, an interpreter, ...) can sit
## beside it and consume the same IR.
import std/[strutils, sets]
import ir, layout

const cReserved = ["auto", "break", "case", "char", "const", "continue", "default", "do",
  "double", "else", "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long",
  "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch",
  "typedef", "union", "unsigned", "void", "volatile", "while", "bool", "true", "false",
  "main", "exit", "printf", "puts", "putchar", "stdin", "stdout", "stderr", "errno", "NULL",
  "EOF", "abs", "free", "malloc", "calloc", "realloc", "abort", "assert", "alignas", "alignof",
  "atomic", "complex", "imaginary", "noreturn", "static_assert", "thread_local", "int8_t",
  "int16_t", "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "size_t"]

type Em = object
  o: string
  ind: int
  lastLine: int
  lines: bool

proc cName(name: string): string =
  ## Variables keep their texel names unless C would misread them.
  if name in cReserved: name & "_" else: name

proc cFn(name: string): string = "u_" & name

var classes: seq[Ty]     ## every class of the program, base classes before the classes derived from them
var funcNames: HashSet[string]   ## texel function names, to find which classes define a method

proc fpath(cls: Ty, fname: string): string =
  ## C member path of field `fname` in class `cls`: each step up the inheritance chain is `tx_base.`
  var cur = plainClass(cls)
  var path = ""
  while not cur.isNil:
    for f in cur.fields:
      if f.name == fname: return path & cName(fname)
    path.add "tx_base."
    cur = cur.super
  cName(fname)

proc implOf(k: Ty, m: string): string =
  ## Name of the function that runs method `m` for an object of class `k` ("" if there is none).
  var cur = plainClass(k)
  while not cur.isNil:
    if (cur.sname & "__" & m) in funcNames: return cur.sname & "__" & m
    cur = cur.super
  ""

proc classNamed(name: string): Ty =
  for k in classes:
    if k.sname == name: return k
  nil

proc needsDispatch(sname: string, m: string): bool =
  ## Does some class derived from `sname` run a different function for `m` than `sname` does?
  let s = classNamed(sname)
  if s.isNil: return false
  let base = implOf(s, m)
  for k in classes:
    if isSubclass(k, s) and implOf(k, m) != base: return true
  false

var ifaceTys: seq[Ty]    ## the interfaces of the program
var isTys: seq[Ty]       ## class/interface types asked about with `is` or a downcast (each gets a `tx_is_*` helper)
var moveTys: seq[Ty]     ## enum types moved out of a variable (each gets a `tx_move_*` helper)
var ownElems: seq[Ty]    ## element types of `own[T]` met so far (each gets box/take/free helpers)
var arrTagsSeen: HashSet[string]
var arrTypes: seq[Ty]    ## array element types met so far (one set of generated functions each)
var fnTypes: seq[Ty]    ## function-pointer types met so far; each gets a typedef `tx_fn_N`

proc cType(t: Ty): string

proc noteIs(t: Ty) =
  for x in isTys:
    if x.sname == t.sname: return
  isTys.add t

proc mangle(s: string): string =
  for ch in s:
    if ch.isAlphaNumeric or ch == '_': result.add ch
    elif ch == '*': result.add "P"
    else: result.add "_"

proc arrTag(elem: Ty): string = "s_arr_" & mangle(cType(elem))

proc cType(t: Ty): string =
  case t.kind
  of tyArray:
    let tag = arrTag(t.elem)
    if tag notin arrTagsSeen:               # the C name decides: `T` and `T?` are one array type in C
      arrTagsSeen.incl tag
      arrTypes.add t.elem
    tag & "*"
  of tyStr: "tx_str"
  of tyStruct: (if t.cname.len > 0: t.cname else: "s_" & t.sname)
  of tyClass: (if t.isIface: "tx_obj *" else: "s_" & t.sname & "*")
  of tyWeak: (if t.elem.isIface: "tx_obj *" else: "s_" & t.elem.sname & "*")
  of tyOwn:
    var known = false
    for o in ownElems:
      if o == t.elem: known = true
    if not known: ownElems.add t.elem
    cType(t.elem) & "*"
  of tyClosure: "tx_clo*"
  of tyEnum: (if isPlainEnum(t): "int32_t" else: "s_" & t.sname)
  of tyPtr: (if t.cname.len > 0: t.cname else: cType(t.elem) & "*")
  of tyFn:
    if t.cname.len > 0 and not t.cname.contains('('): return t.cname   # a typedef name from C
    var idx = -1
    for i, f in fnTypes:
      if f == t and f.cname == t.cname: idx = i
    if idx < 0:
      fnTypes.add t
      idx = fnTypes.high
    "tx_fn_" & $idx
  of tyInt: (if t.cname.len > 0: t.cname else: t.name)
  else: t.name

proc tagOf(t: Ty): string = "s_" & t.sname     ## the C struct name of a texel struct or class

proc retainText(t: Ty, e: string): string =
  ## C text that counts one more reference to every reference the value `e` owns, and yields it.
  case t.kind
  of tyClass, tyArray, tyClosure: "((" & cType(t) & ")tx_retain_(" & e & "))"
  of tyWeak: "((" & cType(t) & ")tx_weak_retain(" & e & "))"
  of tyOwn: "(tx_no_copy(), " & e & ")"     # never runs: the checker only lets an own value move
  of tyStr: "tx_retain_str(" & e & ")"
  else: "tx_retain_" & tagOf(t) & "(" & e & ")"

proc releaseText(t: Ty, e: string): string =
  case t.kind
  of tyClass, tyArray, tyClosure: "tx_release_(" & e & ")"
  of tyWeak: "tx_weak_release(" & e & ")"
  of tyOwn: "tx_own_free_" & mangle(cType(t.elem)) & "(" & e & ")"
  of tyStr: "tx_release_str(" & e & ")"
  else: "tx_release_" & tagOf(t) & "(" & e & ")"

proc cStrBytes(s: string): string =
  for ch in s:
    case ch
    of '"': result.add "\\\""
    of '\\': result.add "\\\\"
    of '?': result.add "\\?"
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    elif ord(ch) >= 32 and ord(ch) < 127: result.add ch
    else: result.add "\\" & toOct(ord(ch), 3)

proc locStr(l: Loc): string = "\"" & cStrBytes(l.file & ":" & $l.line) & "\""

proc key(t: Ty): string =
  ## Suffix of the runtime helper family for an integer type: i32, u8, ...
  (if t.signed: "i" else: "u") & $t.bits

proc intLiteral(e: IExpr): string =
  let t = e.ty
  let v = e.ival
  let b = $t.bits
  if t.signed:
    let lo = if t.bits == 64: low(int64) else: -(1'i64 shl (t.bits - 1))
    if v == lo: return "INT" & b & "_MIN"
    result = "INT" & b & "_C(" & $v & ")"
  else:
    result = "UINT" & b & "_C(" & $cast[uint64](v) & ")"
  if t.sizeT: result = "((size_t)" & result & ")"

proc floatLiteral(e: IExpr): string =
  var s = $e.fval
  if not (s.contains('.') or s.contains('e') or s.contains('n') or s.contains('N')): s.add ".0"
  if e.ty.bits == 32: "((float)" & s & ")" else: s

proc ex(e: IExpr): string

proc arith(e: IExpr): string =
  let a = ex(e.args[0])
  let b = ex(e.args[1])
  let t = e.args[0].ty
  let ct = cType(t)
  let loc = locStr(e.loc)
  if t.kind == tyFloat:
    let sym = case e.op
      of opAdd: "+"
      of opSub: "-"
      of opMul: "*"
      else: "/"
    return "(" & a & " " & sym & " " & b & ")"
  # integers from here on
  let k = key(t)
  let signedFn = t.signed
  proc viaFn(name: string): string =
    ## runtime helper call; size_t goes through the same-width unsigned helper
    if t.sizeT:
      "((size_t)tx_" & name & "_" & k & "((uint64_t)(" & a & "), (uint64_t)(" & b & "), " & loc & "))"
    else: "tx_" & name & "_" & k & "(" & a & ", " & b & ", " & loc & ")"
  case e.op
  of opAdd, opSub, opMul:
    let sym = case e.op
      of opAdd: "+"
      of opSub: "-"
      else: "*"
    if signedFn:
      viaFn(case e.op
            of opAdd: "add"
            of opSub: "sub"
            else: "mul")
    else: "((" & ct & ")(" & a & " " & sym & " " & b & "))"
  of opDiv: viaFn("div")
  of opMod: viaFn("mod")
  of opWAdd, opWSub, opWMul:
    let sym = case e.op
      of opWAdd: "+"
      of opWSub: "-"
      else: "*"
    if signedFn:
      let u = "uint" & $t.bits & "_t"
      "((" & ct & ")((" & u & ")" & a & " " & sym & " (" & u & ")" & b & "))"
    else: "((" & ct & ")(" & a & " " & sym & " " & b & "))"
  of opSAdd: viaFn("sadd")
  of opSSub: viaFn("ssub")
  of opSMul: viaFn("smul")
  of opAnd, opOr, opXor:
    let sym = case e.op
      of opAnd: "&"
      of opOr: "|"
      else: "^"
    "((" & ct & ")(" & a & " " & sym & " " & b & "))"
  of opShl, opShr:
    let nm = if e.op == opShl: "shl" else: "shr"
    let cnt = "(int64_t)(" & b & ")"
    if t.sizeT: "((size_t)tx_" & nm & "_" & k & "((uint64_t)(" & a & "), " & cnt & ", " & loc & "))"
    else: "tx_" & nm & "_" & k & "(" & a & ", " & cnt & ", " & loc & ")"
  else: "/* bad op */"

proc ex(e: IExpr): string =
  case e.kind
  of ieNone: ""
  of ieInt: intLiteral(e)
  of ieFloat: floatLiteral(e)
  of ieBool: (if e.ival != 0: "true" else: "false")
  of ieStr: "TX_STR(\"" & cStrBytes(e.sval) & "\")"
  of ieVar: cName(e.sval)
  of ieUnary:
    let a = ex(e.args[0])
    case e.uop
    of uoNot: "(!" & a & ")"
    of uoBitNot: "((" & cType(e.ty) & ")~" & a & ")"
    of uoNeg:
      if e.ty.kind == tyFloat: "(-" & a & ")"
      elif e.ty.signed: "tx_neg_" & key(e.ty) & "(" & a & ", " & locStr(e.loc) & ")"
      else: "((" & cType(e.ty) & ")(0u - " & a & "))"
  of ieBinary:
    case e.op
    of opEq, opNe, opLt, opLe, opGt, opGe:
      let sym = case e.op
        of opEq: "=="
        of opNe: "!="
        of opLt: "<"
        of opLe: "<="
        of opGt: ">"
        else: ">="
      "(" & ex(e.args[0]) & " " & sym & " " & ex(e.args[1]) & ")"
    of opLAnd: "(" & ex(e.args[0]) & " && " & ex(e.args[1]) & ")"
    of opLOr: "(" & ex(e.args[0]) & " || " & ex(e.args[1]) & ")"
    else: arith(e)
  of ieCast:
    let a = e.args[0]
    if a.ty.kind == tyFloat and e.ty.kind == tyInt:
      let inner = if a.ty.bits == 32: "(double)" & ex(a) else: ex(a)
      let call = "tx_f2i_" & key(e.ty) & "(" & inner & ", " & locStr(e.loc) & ")"
      if e.ty.sizeT: "((size_t)" & call & ")" else: call
    else: "((" & cType(e.ty) & ")" & ex(a) & ")"
  of ieCall:
    var parts: seq[string]
    for a in e.args: parts.add ex(a)
    if e.vcls.len > 0:
      for i in ifaceTys:
        if i.sname == e.vcls: return "tx_vc_" & e.vcls & "__" & e.vname & "(" & parts.join(", ") & ")"
      if needsDispatch(e.vcls, e.vname): return "tx_vc_" & e.vcls & "__" & e.vname & "(" & parts.join(", ") & ")"
      # not overridden below: call the one version, with the object seen as the class that defines it
      parts[0] = "((s_" & e.sval[0 ..< e.sval.len - e.vname.len - 2] & " *)" & parts[0] & ")"
    cFn(e.sval) & "(" & parts.join(", ") & ")"
  of ieBuiltin:
    case e.builtin
    of bWriteStr: "tx_write_str(" & ex(e.args[0]) & ")"
    of bWriteInt: "tx_write_i64(" & ex(e.args[0]) & ")"
    of bWriteUint: "tx_write_u64(" & ex(e.args[0]) & ")"
    of bWriteFloat: "tx_write_f64(" & ex(e.args[0]) & ", " & $e.ival & ")"
    of bWriteBool: "tx_write_bool(" & ex(e.args[0]) & ")"
    of bNewline: "tx_newline()"
    of bStrEq: "tx_str_eq(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ")"
    of bStrCmp: "tx_str_cmp(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ")"
    of bStrSlice: "tx_str_slice(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ", " & ex(e.args[2]) & ", " & locStr(e.loc) & ")"
    of bStrFrom: "tx_str_new((const char *)(" & ex(e.args[0]) & "), " & ex(e.args[1]) & ", " & locStr(e.loc) & ")"
    of bStrLen: "(" & ex(e.args[0]) & ").n"
    of bStrAt: "tx_str_at(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ", " & locStr(e.loc) & ")"
    of bArrLen: "(" & ex(e.args[0]) & ")->len"
    of bArrPtr: "(" & ex(e.args[0]) & ")->data"
    of bStrCStr: "((char *)(" & ex(e.args[0]) & ").p)"
    of bArgCount: "((int32_t)tx_argc)"
    of bArg: "tx_arg(" & ex(e.args[0]) & ", " & locStr(e.loc) & ")"
    of bHash:
      (if e.args[0].ty.kind == tyStr: "tx_hash_str(" & ex(e.args[0]) & ")" else: "tx_hash_u64((uint64_t)(" & ex(e.args[0]) & "))")
    of bPanic:
      (if e.args.len > 0: "tx_panic_str(" & ex(e.args[0]) & ", " & locStr(e.loc) & ")"
       else: "tx_panic(\"" & cStrBytes(e.sval) & "\", " & locStr(e.loc) & ")")
    of bWeakNew: "((" & cType(e.ty) & ")tx_weak_retain(" & ex(e.args[0]) & "))"
    of bWeakGet: "((" & cType(e.ty) & ")tx_weak_get(" & ex(e.args[0]) & "))"
    of bArrPush:
      "tx_arr_push_" & mangle(cType(e.args[0].ty.elem)) & "(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ", " &
        locStr(e.loc) & ")"
    of bArrPop:
      "tx_arr_pop_" & mangle(cType(e.args[0].ty.elem)) & "(" & ex(e.args[0]) & ", " & locStr(e.loc) & ")"
    of bStrCat: "tx_str_cat(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ", " & locStr(e.loc) & ")"
    of bAlloc:
      "((" & cType(e.tyArg) & "*)tx_alloc(" & ex(e.args[0]) & ", sizeof(" & cType(e.tyArg) & "), " &
        locStr(e.loc) & "))"
    of bFree: "free(" & ex(e.args[0]) & ")"
  of ieSelect: "(" & ex(e.args[0]) & " ? " & ex(e.args[1]) & " : " & ex(e.args[2]) & ")"
  of ieBox: "tx_box_" & mangle(cType(e.ty.elem)) & "(" & ex(e.args[0]) & ", " & locStr(e.loc) & ")"
  of ieTake:
    if e.ty.kind == tyOwn: "tx_take_" & mangle(cType(e.ty.elem)) & "(&" & ex(e.args[0]) & ")"
    else:
      var known = false
      for t in moveTys:
        if t == e.ty: known = true
      if not known: moveTys.add e.ty
      "tx_move_" & tagOf(e.ty) & "(&" & ex(e.args[0]) & ")"
  of ieField:
    if e.args[0].ty.kind == tyClass: ex(e.args[0]) & "->" & fpath(e.args[0].ty, e.sval)
    else: ex(e.args[0]) & "." & cName(e.sval)
  of ieIsA:
    noteIs(e.tyArg)
    "tx_is_" & e.tyArg.sname & "(" & ex(e.args[0]) & ")"
  of ieDowncast:
    noteIs(e.tyArg)
    "((" & cType(e.ty) & ")tx_as_" & e.tyArg.sname & "(" & ex(e.args[0]) & ", " & (if e.ty.nullable: "1" else: "0") & ", " & locStr(e.loc) & "))"
  of ieRetain: retainText(e.args[0].ty, ex(e.args[0]))
  of ieVariantNew:
    let v = e.ty.variants[int(e.ival)]
    let tagc = "s_" & e.ty.sname & "_" & cName(v.name)
    if isPlainEnum(e.ty): tagc
    elif v.fields.len == 0: "((" & cType(e.ty) & "){ .tag = " & tagc & " })"
    else:
      var parts: seq[string]
      for a in e.args: parts.add ex(a)
      "((" & cType(e.ty) & "){ .tag = " & tagc & ", .u.v_" & cName(v.name) & " = { " & parts.join(", ") & " } })"
  of ieTagOf:
    if isPlainEnum(e.args[0].ty): "(" & ex(e.args[0]) & ")" else: "(" & ex(e.args[0]) & ").tag"
  of ieVarField:
    "(" & ex(e.args[0]) & ").u.v_" & cName(e.args[0].ty.variants[int(e.ival)].name) & "." & cName(e.sval)
  of ieClosure: "tx_mk_env_" & $e.ival & "(" & (block:
      var parts: seq[string]
      for a in e.args: parts.add ex(a)
      parts.add locStr(e.loc)
      parts.join(", ")) & ")"
  of ieCallClosure:
    var ps = @["tx_clo*"]
    for a in e.args[1 .. ^1]: ps.add cType(a.ty)
    var args = @[ex(e.args[0])]
    for a in e.args[1 .. ^1]: args.add ex(a)
    "((" & cType(e.ty) & " (*)(" & ps.join(", ") & "))(" & ex(e.args[0]) & ")->fn)(" & args.join(", ") & ")"
  of ieEnvField: "((tx_env_" & $e.ival & " *)tx_env)->c" & $e.sval
  of ieArrAt:
    "(*tx_arr_at_" & mangle(cType(e.ty)) & "(" & ex(e.args[0]) & ", " & ex(e.args[1]) & ", " & locStr(e.loc) & "))"
  of ieArrayLit:
    let m = mangle(cType(e.ty.elem))
    if e.args.len == 0: "tx_arr_new_" & m & "(0, " & locStr(e.loc) & ")"
    else:
      var parts: seq[string]
      for a in e.args: parts.add ex(a)
      "tx_arr_lit_" & m & "(" & $e.args.len & ", (" & cType(e.ty.elem) & "[]){ " & parts.join(", ") &
        " }, " & locStr(e.loc) & ")"
  of ieInterp:
    var parts = @["tx_sink_push()"]
    for a in e.args: parts.add ex(a)
    parts.add "tx_sink_pop(" & locStr(e.loc) & ")"
    "(" & parts.join(", ") & ")"
  of ieNullCheck: "((" & cType(e.ty) & ")tx_nn(" & ex(e.args[0]) & ", " & locStr(e.loc) & "))"
  of ieNew:
    var parts: seq[string]
    for a in e.args: parts.add ex(a)
    parts.add locStr(e.loc)
    "tx_new_" & tagOf(e.ty) & "(" & parts.join(", ") & ")"
  of ieStructLit:
    var parts: seq[string]
    for k, a in e.args:
      if not a.isNil: parts.add "." & cName(e.ty.fields[k].name) & " = " & ex(a)
    "((" & cType(e.ty) & "){ " & parts.join(", ") & " })"
  of ieAddr: "(&" & ex(e.args[0]) & ")"
  of ieDeref: "(*" & ex(e.args[0]) & ")"
  of ieIndex: ex(e.args[0]) & "[" & ex(e.args[1]) & "]"
  of ieNull: "((" & cType(e.ty) & ")NULL)"
  of ieSizeof: "((size_t)sizeof(" & cType(e.tyArg) & "))"
  of ieCCall:
    var parts: seq[string]
    for a in e.args: parts.add ex(a)
    e.sval & "(" & parts.join(", ") & ")"
  of ieCallPtr:
    var parts: seq[string]
    for a in e.args[1 .. ^1]: parts.add ex(a)
    "(" & ex(e.args[0]) & ")(" & parts.join(", ") & ")"
  of ieFnRef: cFn(e.sval)
  of ieCStr: "((char*)\"" & cStrBytes(e.sval) & "\")"
  of ieCVar: e.sval

# ---------------------------------------------------------------- statements

proc condText(e: IExpr): string =
  ## `if ((a == b))` makes clang warn; drop one pair of parentheses that wraps the whole text.
  let s = ex(e)
  if s.len < 2 or s[0] != '(' or s[^1] != ')': return s
  var depth = 0
  var inStr = false
  var i = 0
  while i < s.len:
    let ch = s[i]
    if inStr:
      if ch == '\\': inc i
      elif ch == '"': inStr = false
    elif ch == '"': inStr = true
    elif ch == '(': inc depth
    elif ch == ')':
      dec depth
      if depth == 0 and i < s.high: return s
    inc i
  s[1 .. ^2]

proc put(em: var Em, s: string) = em.o.add "  ".repeat(em.ind) & s & "\n"

proc lineDirective(em: var Em, l: Loc) =
  if em.lines and l.line != em.lastLine and l.line > 0:
    em.o.add "#line " & $l.line & " \"" & cStrBytes(l.file) & "\"\n"
    em.lastLine = l.line

proc stmts(em: var Em, body: seq[IStmt])

proc stmt1(em: var Em, s: IStmt, directive = true) =
  if directive: lineDirective(em, s.loc)
  case s.kind
  of isVar:
    if s.a.isNil:
      if (s.ty.kind in {tyStruct, tyEnum} and needsRc(s.ty)) or s.ty.kind == tyStr:
        em.put cType(s.ty) & " " & cName(s.name) & "; memset(&" & cName(s.name) & ", 0, sizeof " & cName(s.name) & ");"
      elif s.ty.kind in {tyClass, tyArray, tyClosure, tyWeak, tyOwn}: em.put cType(s.ty) & " " & cName(s.name) & " = NULL;"
      else: em.put cType(s.ty) & " " & cName(s.name) & ";"
    else: em.put cType(s.ty) & " " & cName(s.name) & " = " & ex(s.a) & ";"
  of isAssign: em.put ex(s.a) & " = " & ex(s.b) & ";"
  of isRelease: em.put releaseText(s.a.ty, ex(s.a)) & ";"
  of isIf:
    em.put "if (" & condText(s.a) & ") {"
    inc em.ind
    stmts(em, s.body)
    dec em.ind
    var els = s.els
    while els.len == 1 and els[0].kind == isIf:
      let nxt = els[0]
      em.put "} else if (" & condText(nxt.a) & ") {"
      inc em.ind
      stmts(em, nxt.body)
      dec em.ind
      els = nxt.els
    if els.len > 0:
      em.put "} else {"
      inc em.ind
      stmts(em, els)
      dec em.ind
    em.put "}"
  of isWhile:
    em.put "while (" & condText(s.a) & ") {"
    inc em.ind
    stmts(em, s.body)
    dec em.ind
    em.put "}"
  of isForRange:
    let t = cType(s.ty)
    let v = cName(s.name)
    em.put "{"
    inc em.ind
    em.put "const " & t & " tx_lo = " & ex(s.a) & ";"
    em.put "const " & t & " tx_hi = " & ex(s.b) & ";"
    if s.inclusive:
      # `a..=b` must also work when b is the largest value of the type
      em.put "bool tx_done = tx_lo > tx_hi;"
      em.put "for (" & t & " " & v & " = tx_lo; !tx_done; tx_done = (" & v & " == tx_hi), " &
             v & " = (" & t & ")(" & v & " + (" & t & ")!tx_done)) {"
    else:
      em.put "for (" & t & " " & v & " = tx_lo; " & v & " < tx_hi; " & v & "++) {"
    inc em.ind
    stmts(em, s.body)
    dec em.ind
    em.put "}"
    dec em.ind
    em.put "}"
  of isBreak: em.put "break;"
  of isContinue: em.put "continue;"
  of isReturn:
    if s.a.isNil: em.put "return;" else: em.put "return " & ex(s.a) & ";"
  of isExpr: em.put ex(s.a) & ";"
  of isBlock:
    em.put "{"
    inc em.ind
    stmts(em, s.body)
    dec em.ind
    em.put "}"

proc stmts(em: var Em, body: seq[IStmt]) =
  for s in body: stmt1(em, s)

proc layoutCheckText(prog: IProgram): string

proc emitC*(prog: IProgram, lineDirectives = true, lib = false, layoutChecks = false): string =
  ## C11 source text for the whole program.
  fnTypes = @[]
  arrTypes = @[]
  arrTagsSeen.clear()
  classes = @[]
  ifaceTys = prog.ifaces
  isTys = @[]
  ownElems = @[]
  moveTys = @[]
  funcNames.clear()
  for st in prog.structs:
    if st.kind == tyClass: classes.add st
  for f in prog.funcs: funcNames.incl f.name
  var em = Em(lines: lineDirectives)
  proc sig(f: IFunc): string =
    var ps: seq[string]
    for (n, t) in f.params: ps.add cType(t) & " " & cName(n)
    (if f.cname.len > 0: "TX_EXPORT " else: "") & cType(f.ret) & " " &
      (if f.cname.len > 0: f.cname else: cFn(f.name)) & "(" & (if ps.len == 0: "void" else: ps.join(", ")) & ")"
  # sections are built first because printing types discovers the function-pointer typedefs
  var protos = ""
  for f in prog.funcs:
    if not f.abstract: protos.add sig(f) & ";\n"
  # virtual calls: for each class and method that a derived class overrides, one function that picks
  # the version by the object's drop function (which is unique to its class). Closed world: every class is known.
  var vcProtos = ""
  var vcBodies = ""
  for s in classes:
    var seen: HashSet[string]
    var anc = s
    while not anc.isNil:
      let pre = anc.sname & "__"
      for f in prog.funcs:
        if not f.name.startsWith(pre): continue
        let m = f.name[pre.len .. ^1]
        if m in seen or not needsDispatch(s.sname, m): continue
        seen.incl m
        let base = implOf(s, m)
        var info: IFunc
        for g in prog.funcs:
          if g.name == base: info = g
        var ps: seq[string] = @[tagOf(s) & " *self"]
        var rest: seq[string]
        for i in 1 ..< info.params.len:
          ps.add cType(info.params[i].ty) & " a" & $i
          rest.add "a" & $i
        let head = "TX_UNUSED static inline " & cType(info.ret) & " tx_vc_" & s.sname & "__" & m & "(" & ps.join(", ") & ")"
        vcProtos.add head & ";\n"
        proc callOf(impl: string): string =
          let owner = impl[0 ..< impl.len - m.len - 2]
          cFn(impl) & "(" & (@["(s_" & owner & " *)self"] & rest).join(", ") & ")"
        let isVoid = info.ret.kind == tyVoid
        vcBodies.add head & " {\n"
        for k in classes:
          if not isSubclass(k, s) or implOf(k, m) == base: continue
          let c = callOf(implOf(k, m))
          vcBodies.add "  if (((tx_obj *)self)->drop == tx_drop_" & tagOf(k) & ") " &
            (if isVoid: "{ " & c & "; return; }\n" else: "return " & c & ";\n")
        let last = callOf(base)
        vcBodies.add (if isVoid: "  " & last & ";\n}\n\n" else: "  return " & last & ";\n}\n\n")
      anc = anc.super
  var structDefs = ""
  for st in prog.structs:
    if st.kind == tyEnum:
      var names: seq[string]
      for v in st.variants: names.add tagOf(st) & "_" & cName(v.name)
      structDefs.add "enum { " & names.join(", ") & " };\n"
      if isPlainEnum(st): continue
      structDefs.add "struct " & tagOf(st) & " {\n  int32_t tag;\n  union {\n"
      for v in st.variants:
        if v.fields.len == 0: continue
        structDefs.add "    struct {"
        for (fname, ft) in v.fields: structDefs.add " " & cType(ft) & " " & cName(fname) & ";"
        structDefs.add " } v_" & cName(v.name) & ";\n"
      structDefs.add "  } u;\n};\n"
      continue
    structDefs.add "struct " & tagOf(st) & " {\n"
    if st.kind == tyClass:
      structDefs.add (if st.super.isNil: "  tx_obj tx_hdr;\n" else: "  " & tagOf(st.super) & " tx_base;\n")
    for (fname, ft) in st.fields: structDefs.add "  " & cType(ft) & " " & cName(fname) & ";\n"
    structDefs.add "};\n"
  # retain/release helpers for structs that hold counted references, then the class machinery
  var rcDefs = ""
  for st in prog.structs:
    if st.kind == tyEnum and needsRc(st):
      let t = cType(st)
      let tg = tagOf(st)
      rcDefs.add "TX_UNUSED static inline " & t & " tx_retain_" & tg & "(" & t & " v) {\n  switch (v.tag) {\n"
      for v in st.variants:
        var any = false
        for (fname, ft) in v.fields:
          if needsRc(ft):
            if not any: rcDefs.add "  case " & tg & "_" & cName(v.name) & ":\n"
            any = true
            rcDefs.add "    (void)" & retainText(ft, "v.u.v_" & cName(v.name) & "." & cName(fname)) & ";\n"
        if any: rcDefs.add "    break;\n"
      rcDefs.add "  default: break;\n  }\n  return v;\n}\n"
      rcDefs.add "TX_UNUSED static inline void tx_release_" & tg & "(" & t & " v) {\n  switch (v.tag) {\n"
      for v in st.variants:
        var any = false
        for (fname, ft) in v.fields:
          if needsRc(ft):
            if not any: rcDefs.add "  case " & tg & "_" & cName(v.name) & ":\n"
            any = true
            rcDefs.add "    " & releaseText(ft, "v.u.v_" & cName(v.name) & "." & cName(fname)) & ";\n"
        if any: rcDefs.add "    break;\n"
      rcDefs.add "  default: break;\n  }\n}\n"
    if st.kind == tyStruct and needsRc(st):
      let t = cType(st)
      rcDefs.add "TX_UNUSED static inline " & t & " tx_retain_" & tagOf(st) & "(" & t & " v) {\n"
      for (fname, ft) in st.fields:
        if needsRc(ft): rcDefs.add "  (void)" & retainText(ft, "v." & cName(fname)) & ";\n"
      rcDefs.add "  return v;\n}\nTX_UNUSED static inline void tx_release_" & tagOf(st) & "(" & t & " v) {\n"
      for (fname, ft) in st.fields:
        if needsRc(ft): rcDefs.add "  " & releaseText(ft, "v." & cName(fname)) & ";\n"
      rcDefs.add "}\n"
  for st in prog.structs:
    if st.kind == tyClass:
      let tag = tagOf(st)
      var ps: seq[string]
      for (fname, ft) in fieldList(st): ps.add cType(ft) & " " & cName(fname)
      ps.add "const char *tx_loc"               # not `loc` or `o`: a field may have that name
      rcDefs.add "TX_UNUSED static inline void tx_drop_" & tag & "(void *p);\n"
      if (st.sname & "__drop") in funcNames: rcDefs.add "void " & cFn(st.sname & "__drop") & "(" & tag & " *self);\n"
      rcDefs.add "TX_UNUSED static inline " & tag & " *tx_new_" & tag & "(" & ps.join(", ") & ") {\n"
      rcDefs.add "  " & tag & " *tx_o = (" & tag & " *)tx_new_obj(sizeof(" & tag & "), tx_drop_" & tag & ", tx_loc);\n"
      for (fname, _) in fieldList(st): rcDefs.add "  tx_o->" & fpath(st, fname) & " = " & cName(fname) & ";\n"
      rcDefs.add "  return tx_o;\n}\nTX_UNUSED static inline void tx_drop_" & tag & "(void *p) {\n  " & tag & " *o = (" & tag & " *)p;\n"
      # user `fn drop(self)` hooks, most derived first; the object counts as alive (rc 1) while they run
      var hooks: seq[string]
      var anc = st
      while not anc.isNil:
        if (anc.sname & "__drop") in funcNames: hooks.add "  " & cFn(anc.sname & "__drop") & "((s_" & anc.sname & " *)o);\n"
        anc = anc.super
      if hooks.len > 0:
        rcDefs.add "  ((tx_obj *)o)->rc = 1;\n" & hooks.join("") &
          "  if (((tx_obj *)o)->rc != 1) tx_panic(\"an object was kept alive by its drop method\", \"drop\");\n  ((tx_obj *)o)->rc = 0;\n"
      for (fname, ft) in fieldList(st):
        if needsRc(ft): rcDefs.add "  " & releaseText(ft, "o->" & fpath(st, fname)) & ";\n"
      rcDefs.add "}\n"
  var envDefs = ""
  for i, cl in prog.closures:
    let id = $(i + 1)
    let tag = "tx_env_" & id
    envDefs.add "typedef struct " & tag & " { tx_clo base;"
    for k, f in cl.captures: envDefs.add " " & cType(f.ty) & " c" & $k & ";"
    envDefs.add " } " & tag & ";\n"
    envDefs.add "TX_UNUSED static void tx_drop_env_" & id & "(void *p) {\n  " & tag & " *o = (" & tag & " *)p;\n"
    for k, f in cl.captures:
      if needsRc(f.ty): envDefs.add "  " & releaseText(f.ty, "o->c" & $k) & ";\n"
    envDefs.add "}\n"
    var ps: seq[string]
    for k, f in cl.captures: ps.add cType(f.ty) & " c" & $k
    ps.add "const char *loc"
    envDefs.add "TX_UNUSED static tx_clo *tx_mk_env_" & id & "(" & ps.join(", ") & ") {\n"
    envDefs.add "  " & tag & " *o = (" & tag & " *)tx_new_obj(sizeof(" & tag & "), tx_drop_env_" & id & ", loc);\n"
    envDefs.add "  o->base.fn = (void (*)(void))" & cFn(cl.lambda) & ";\n"
    for k, f in cl.captures: envDefs.add "  o->c" & $k & " = c" & $k & ";\n"
    envDefs.add "  return &o->base;\n}\n"
  var bodies = ""
  for f in prog.funcs:
    if f.abstract: continue
    em.lastLine = 0
    em.o = ""
    em.ind = 1
    stmts(em, f.body)
    bodies.add sig(f) & " {\n" & em.o & "}\n\n"
  var fnDefs = ""
  var k = 0
  while k < fnTypes.len:           # a typedef's own parameter types may add more
    let ft = fnTypes[k]
    var ps: seq[string]
    for p in ft.params: ps.add cType(p)
    if ft.variadic: ps.add "..."
    if ps.len == 0: ps.add "void"
    if ft.cname.contains("(*)"):    # keep C's own spelling so `const` parameters match
      fnDefs.add "typedef " & ft.cname.replace("(*)", "(*tx_fn_" & $k & ")") & ";\n"
    else:
      fnDefs.add "typedef " & cType(ft.ret) & " (*tx_fn_" & $k & ")(" & ps.join(", ") & ");\n"
    inc k
  var arrDefs = ""
  var ak = 0
  while ak < arrTypes.len:          # an element type may itself be an array
    let el = arrTypes[ak]
    inc ak
    let E = cType(el)
    let tag = arrTag(el)
    let m = mangle(E)
    arrDefs.add "struct " & tag & " { tx_obj tx_hdr; size_t len, cap; " & E & " *data; };\n"
    arrDefs.add "TX_UNUSED static inline void tx_drop_arr_" & m & "(void *p) {\n  " & tag & " *a = (" & tag & " *)p;\n"
    if needsRc(el):
      arrDefs.add "  for (size_t i = 0; i < a->len; i++) " & releaseText(el, "a->data[i]") & ";\n"
    arrDefs.add "  free(a->data);\n}\n"
    arrDefs.add "TX_UNUSED static inline " & tag & " *tx_arr_new_" & m & "(size_t cap, const char *loc) {\n"
    arrDefs.add "  " & tag & " *a = (" & tag & " *)tx_new_obj(sizeof(" & tag & "), tx_drop_arr_" & m & ", loc);\n"
    arrDefs.add "  if (cap) { if (cap > SIZE_MAX / sizeof(" & E & ")) tx_panic(\"array too large\", loc);\n"
    arrDefs.add "    a->data = (" & E & " *)malloc(cap * sizeof(" & E & ")); if (!a->data) tx_panic(\"out of memory\", loc); a->cap = cap; }\n"
    arrDefs.add "  return a;\n}\n"
    arrDefs.add "TX_UNUSED static inline " & tag & " *tx_arr_lit_" & m & "(size_t n, " & E & " *src, const char *loc) {\n"
    arrDefs.add "  " & tag & " *a = tx_arr_new_" & m & "(n, loc);\n  memcpy(a->data, src, n * sizeof(" & E & "));\n  a->len = n;\n  return a;\n}\n"
    arrDefs.add "TX_UNUSED static inline void tx_arr_push_" & m & "(" & tag & " *a, " & E & " v, const char *loc) {\n"
    arrDefs.add "  if (a->len == a->cap) {\n    size_t nc = tx_arr_grow(a->cap, sizeof(" & E & "), loc);\n"
    arrDefs.add "    " & E & " *nd = (" & E & " *)realloc(a->data, nc * sizeof(" & E & "));\n"
    arrDefs.add "    if (!nd) tx_panic(\"out of memory\", loc);\n    a->data = nd; a->cap = nc;\n  }\n  a->data[a->len++] = v;\n}\n"
    arrDefs.add "TX_UNUSED static inline " & E & " tx_arr_pop_" & m & "(" & tag & " *a, const char *loc) {\n"
    arrDefs.add "  if (!a->len) tx_panic(\"pop from an empty array\", loc);\n  return a->data[--a->len];\n}\n"
    arrDefs.add "TX_UNUSED static inline " & E & " *tx_arr_at_" & m & "(" & tag & " *a, int64_t i, const char *loc) {\n"
    arrDefs.add "  tx_arr_check(i, a->len, loc);\n  return &a->data[i];\n}\n"
  result = "/* generated by texel from " & prog.file & " - do not edit */\n"
  for inc in prog.includes:
    result.add "#include " & (if inc.quoted: "\"" & inc.name & "\"" else: "<" & inc.name & ">") & "\n"
  result.add "#include \"rt.h\"\n\n"
  for st in prog.structs:
    if st.kind == tyEnum and isPlainEnum(st): continue
    result.add "typedef struct " & tagOf(st) & " " & tagOf(st) & ";\n"
  for el in arrTypes: result.add "typedef struct " & arrTag(el) & " " & arrTag(el) & ";\n"
  if prog.structs.len > 0 or arrTypes.len > 0: result.add "\n"
  if fnDefs.len > 0: result.add fnDefs & "\n"
  # `own[T]`: one block per value, freed by its single owner; helpers per element type
  var ownProtos = ""
  var ownDefs = ""
  var ok = 0
  while ok < ownElems.len:          # freeing an element may involve another own type
    let el = ownElems[ok]
    inc ok
    let T = cType(el)
    let m = mangle(T)
    ownProtos.add "TX_UNUSED static inline " & T & " *tx_box_" & m & "(" & T & " v, const char *loc);\n"
    ownProtos.add "TX_UNUSED static inline " & T & " *tx_take_" & m & "(" & T & " **slot);\n"
    ownProtos.add "TX_UNUSED static inline void tx_own_free_" & m & "(" & T & " *p);\n"
    ownDefs.add "TX_UNUSED static inline " & T & " *tx_box_" & m & "(" & T & " v, const char *loc) {\n"
    ownDefs.add "  " & T & " *p = (" & T & " *)malloc(sizeof(" & T & "));\n  if (!p) tx_panic(\"out of memory\", loc);\n  *p = v;\n  return p;\n}\n"
    ownDefs.add "TX_UNUSED static inline " & T & " *tx_take_" & m & "(" & T & " **slot) {\n  " & T & " *p = *slot;\n  *slot = NULL;\n  return p;\n}\n"
    ownDefs.add "TX_UNUSED static inline void tx_own_free_" & m & "(" & T & " *p) {\n  if (!p) return;\n"
    if needsRc(el): ownDefs.add "  " & releaseText(el, "(*p)") & ";\n"
    ownDefs.add "  free(p);\n}\n"
  # interface calls: one function per interface method that picks the class's version by its drop function
  for f in prog.funcs:
    if not f.abstract: continue
    let sep = f.name.find("__")
    let iname = f.name[0 ..< sep]
    let m = f.name[sep + 2 .. ^1]
    var ifc: Ty
    for i in ifaceTys:
      if i.sname == iname: ifc = i
    var ps: seq[string] = @["tx_obj *self"]
    var rest: seq[string]
    for i in 1 ..< f.params.len:
      ps.add cType(f.params[i].ty) & " a" & $i
      rest.add "a" & $i
    let head = "TX_UNUSED static inline " & cType(f.ret) & " tx_vc_" & f.name & "(" & ps.join(", ") & ")"
    vcProtos.add head & ";\n"
    vcBodies.add head & " {\n"
    for k in classes:
      if not isSubclass(k, ifc): continue
      let impl = implOf(k, m)
      let owner = impl[0 ..< impl.len - m.len - 2]
      let call = cFn(impl) & "(" & (@["(s_" & owner & " *)self"] & rest).join(", ") & ")"
      vcBodies.add "  if (self->drop == tx_drop_" & tagOf(k) & ") " &
        (if f.ret.kind == tyVoid: "{ " & call & "; return; }\n" else: "return " & call & ";\n")
    vcBodies.add "  tx_panic(\"a " & iname & " call on an object that does not implement it\", \"interface\");\n}\n\n"
  var isProtos = ""
  var isDefs = ""
  for t in isTys:
    let tag = "tx_is_" & t.sname
    var tests: seq[string]
    for k in classes:
      if isSubclass(k, t): tests.add "o->drop == tx_drop_" & tagOf(k)
    isProtos.add "TX_UNUSED static inline int " & tag & "(void *p);\n"
    isDefs.add "TX_UNUSED static inline int " & tag & "(void *p) {\n  tx_obj *o = (tx_obj *)p;\n  return o != NULL" &
      (if tests.len > 0: " && (" & tests.join(" || ") & ")" else: " && 0") & ";\n}\n"
    isDefs.add "TX_UNUSED static inline void *tx_as_" & t.sname & "(void *p, int nullable, const char *loc) {\n  if (" & tag &
      "(p)) return p;\n  if (nullable) return NULL;\n  tx_panic(p == NULL ? \"null reference\" : \"this object is not a " & t.sname &
      "\", loc);\n}\n"
  for t in moveTys:
    let T = cType(t)
    ownProtos.add "TX_UNUSED static inline " & T & " tx_move_" & tagOf(t) & "(" & T & " *slot);\n"
    ownDefs.add "TX_UNUSED static inline " & T & " tx_move_" & tagOf(t) & "(" & T & " *slot) {\n  " & T & " v = *slot;\n  memset(slot, 0, sizeof *slot);\n  return v;\n}\n"
  if structDefs.len > 0: result.add structDefs & "\n"
  if ownProtos.len > 0: result.add ownProtos & "\n"
  if rcDefs.len > 0: result.add rcDefs & "\n"
  if arrDefs.len > 0: result.add arrDefs & "\n"
  if ownDefs.len > 0: result.add ownDefs & "\n"
  if isDefs.len > 0: result.add isProtos & isDefs & "\n"
  if prog.globals.len > 0:
    for g in prog.globals: result.add "TX_UNUSED static TX_TLS " & cType(g.ty) & " " & cName(g.name) & ";\n"
    result.add "\n"
  result.add protos & "\n"
  if vcProtos.len > 0: result.add vcProtos & "\n"
  if envDefs.len > 0: result.add envDefs & "\n"
  result.add bodies
  result.add vcBodies
  for f in prog.funcs:
    if f.name == "main" and not lib:
      result.add "int main(int argc, char **argv) {\n  tx_argc = argc;\n  tx_argv = argv;\n#ifdef TX_LEAKCHECK\n  atexit(tx_leakcheck);\n#endif\n"
      if f.ret.kind == tyVoid: result.add "  " & cFn("main") & "();\n  return 0;\n"
      else: result.add "  return " & cFn("main") & "();\n"
      result.add "}\n"
  if layoutChecks: result.add "\n" & layoutCheckText(prog)

proc layoutCheckText(prog: IProgram): string =
  ## `_Static_assert`s of every size and offset that compiler/layout.nim computes: the C compiler checks the interpreter's
  ## idea of where things are in memory against the real structs, for this program.
  var o = "#include <stddef.h>\n"
  proc eq(what: string, c: string, want: int) =
    o.add "_Static_assert(" & c & " == " & $want & ", \"layout: " & what & "\");\n"
  eq("tx_obj size", "sizeof(tx_obj)", objHeader)
  eq("tx_obj.rc", "offsetof(tx_obj, rc)", objRc)
  eq("tx_obj.weak", "offsetof(tx_obj, weak)", objWeak)
  eq("tx_obj.drop", "offsetof(tx_obj, drop)", objDrop)
  eq("tx_str size", "sizeof(tx_str)", layoutOf(Ty(kind: tyStr)).size)
  eq("tx_clo.fn", "offsetof(tx_clo, fn)", cloFn)
  eq("tx_clo size", "sizeof(tx_clo)", cloHeader)
  for st in prog.structs:
    if st.cname.len > 0 or st.opaque: continue            # imported from C: the C compiler's own layout, read from the header
    if st.kind == tyStruct and st.fields.len == 0: continue
    let tag = tagOf(st)
    let l = (if st.kind == tyClass: instanceLayout(st) else: layoutOf(st))
    if st.kind == tyEnum:
      if isPlainEnum(st): continue
      eq(tag & " size", "sizeof(struct " & tag & ")", l.size)
      eq(tag & " align", "_Alignof(struct " & tag & ")", l.align)
      eq(tag & ".u", "offsetof(struct " & tag & ", u)", l.offsets[0])
      for vi, v in st.variants:
        for fi, (fname, _) in v.fields:
          eq(tag & "." & v.name & "." & fname, "offsetof(struct " & tag & ", u.v_" & cName(v.name) & "." & cName(fname) & ")",
             variantFieldOffset(st, vi, fi))
      continue
    eq(tag & " size", "sizeof(struct " & tag & ")", l.size)
    eq(tag & " align", "_Alignof(struct " & tag & ")", l.align)
    for i, f in fieldList(st):
      eq(tag & "." & f.name, "offsetof(struct " & tag & ", " & fpath(st, f.name) & ")", l.offsets[i])
  for el in arrTypes:
    let tag = arrTag(el)
    eq(tag & " size", "sizeof(" & tag & ")", arrSize)
    eq(tag & ".len", "offsetof(" & tag & ", len)", arrLen)
    eq(tag & ".cap", "offsetof(" & tag & ", cap)", arrCap)
    eq(tag & ".data", "offsetof(" & tag & ", data)", arrData)
  for k, cl in prog.closures:
    let id = $(k + 1)
    let l = closureLayout(cl.captures)
    eq("tx_env_" & id & " size", "sizeof(tx_env_" & id & ")", l.size)
    for j in 0 ..< cl.captures.len:
      eq("tx_env_" & id & ".c" & $j, "offsetof(tx_env_" & id & ", c" & $j & ")", l.offsets[j])
  o

proc emitHeader*(prog: IProgram, libName: string): string =
  ## The C header other languages include (or read) for a library built with `texel build --lib`.
  var classes: seq[Ty]
  proc hType(t: Ty): string =
    case t.kind
    of tyClass:
      var known = false
      for k in classes:
        if k.sname == t.sname: known = true
      if not known: classes.add t
      t.sname & "*"
    of tyPtr: hType(t.elem) & "*"
    of tyEnum: "int32_t"
    else: cType(t)
  var protos = ""
  for f in prog.funcs:
    if f.cname.len == 0: continue
    var ps: seq[string]
    for (n, t) in f.params: ps.add hType(t) & " " & cName(n)
    protos.add "  " & hType(f.ret) & " " & f.cname & "(" & (if ps.len == 0: "void" else: ps.join(", ")) & ");\n"
  let guard = "TEXEL_" & libName.toUpperAscii & "_H"
  result = "/* generated by texel from " & prog.file & " - do not edit */\n#ifndef " & guard & "\n#define " & guard &
    "\n#include <stdint.h>\n#include <stddef.h>\n#include <stdbool.h>\n\n#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n"
  for k in classes: result.add "typedef struct s_" & k.sname & " " & k.sname & ";   /* opaque; release it with its _release function */\n"
  if classes.len > 0: result.add "\n"
  result.add protos & "\n#ifdef __cplusplus\n}\n#endif\n#endif\n"
