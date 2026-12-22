## Reading C declarations from a header with libclang, for `import c "x.h" as ns`.
##
## libclang is loaded when a header is first imported (a program that imports no
## C header never needs it). Declarations are indexed by name and converted to IR
## types only when the program uses them, so a header with things texel cannot
## express (bit fields, `long double`, ...) is fine until one of those is used.
##
## What maps to what:
##   * `int`, `unsigned long`, `char`, ... become the `c.*` types: their size comes
##     from the C compiler, and they never mix with `int32_t` and friends without `as`.
##   * stdint names (`uint8_t` ... `int64_t`, `size_t`) become texel's own types.
##   * any other typedef is looked through; `const` is dropped; enums are their integer type.
##   * structs keep their fields when complete and plain, otherwise they are opaque
##     (usable behind pointers and by value, but their fields are not visible).
##   * object-like macros that evaluate to an integer or a float become constants.
import std/[tables, strutils, os, osproc, dynlib]
import ir

const libclangName = "libclang.so(|.22.1|.22|.21.1|.21|.20.1|.20|.19.1|.19|.18.1|.18|.17|.16|.15|.14)"

type
  CXString {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    data: pointer
    flags: cuint
  CXCursor {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    kind: cint
    xdata: cint
    data: array[3, pointer]
  CXType {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    kind: cint
    data: array[2, pointer]
  CXSourceRange {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    p: array[2, pointer]
    b, e: cuint
  CXToken {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    ints: array[4, cuint]
    p: pointer
  CXUnsavedFile {.bycopy.} = object   # by value, as C passes it, even in our callbacks
    filename, contents: cstring
    length: culong
  Visitor = proc(c, parent: CXCursor, data: pointer): cint {.cdecl.}

{.push cdecl, dynlib: libclangName, importc.}
proc clang_createIndex(a, b: cint): pointer
proc clang_parseTranslationUnit(idx: pointer, name: cstring, args: cstringArray, n: cint,
                                unsaved: ptr CXUnsavedFile, nUnsaved: cuint, opts: cuint): pointer
proc clang_getTranslationUnitCursor(tu: pointer): CXCursor
proc clang_visitChildren(parent: CXCursor, v: Visitor, data: pointer): cuint
proc clang_getCursorKind(c: CXCursor): cint
proc clang_getCursorSpelling(c: CXCursor): CXString
proc clang_getCString(s: CXString): cstring
proc clang_disposeString(s: CXString)
proc clang_getCursorType(c: CXCursor): CXType
proc clang_getResultType(t: CXType): CXType
proc clang_getNumArgTypes(t: CXType): cint
proc clang_getArgType(t: CXType, i: cuint): CXType
proc clang_isFunctionTypeVariadic(t: CXType): cuint
proc clang_getPointeeType(t: CXType): CXType
proc clang_getCanonicalType(t: CXType): CXType
proc clang_getTypeDeclaration(t: CXType): CXCursor
proc clang_getTypedefDeclUnderlyingType(c: CXCursor): CXType
proc clang_getEnumDeclIntegerType(c: CXCursor): CXType
proc clang_getEnumConstantDeclValue(c: CXCursor): clonglong
proc clang_Type_getSizeOf(t: CXType): clonglong
proc clang_Type_getNamedType(t: CXType): CXType
proc clang_getTypeSpelling(t: CXType): CXString
proc clang_Cursor_isAnonymous(c: CXCursor): cuint
proc clang_Cursor_isBitField(c: CXCursor): cuint
proc clang_Cursor_isMacroFunctionLike(c: CXCursor): cuint
proc clang_getCursorExtent(c: CXCursor): CXSourceRange
proc clang_tokenize(tu: pointer, r: CXSourceRange, toks: ptr ptr CXToken, n: ptr cuint)
proc clang_getTokenSpelling(tu: pointer, t: CXToken): CXString
proc clang_getTokenKind(t: CXToken): cint
proc clang_disposeTokens(tu: pointer, toks: ptr CXToken, n: cuint)
proc clang_getNumDiagnostics(tu: pointer): cuint
proc clang_getDiagnostic(tu: pointer, i: cuint): pointer
proc clang_getDiagnosticSeverity(d: pointer): cint
proc clang_formatDiagnostic(d: pointer, opts: cuint): CXString
proc clang_defaultDiagnosticDisplayOptions(): cuint
{.pop.}

const
  ckStruct = 2'i32
  ckUnion = 3'i32
  ckEnum = 5'i32
  ckField = 6'i32
  ckEnumConst = 7'i32
  ckFunction = 8'i32
  ckVar = 9'i32
  ckTypedef = 20'i32
  ckMacroDef = 501'i32
  visitContinue = 1.cint

type
  CImportError* = object of CatchableError

  CMemberKind* = enum cmFunc, cmVar, cmInt, cmFloat, cmType
  CMember* = object
    kind*: CMemberKind
    ty*: Ty            ## cmFunc: a tyFn; cmVar: the variable's type; cmType: the type
    ival*: int64       ## cmInt
    fval*: float       ## cmFloat

  Header* = ref object
    name*: string
    target: Target
    tu: pointer
    funcs, vars, types, consts, macros: Table[string, CXCursor]
    records: Table[string, Ty]
    macroDepth: int

proc spell(s: CXString): string =
  let c = clang_getCString(s)
  result = if c.isNil: "" else: $c
  clang_disposeString(s)

proc fail(msg: string) {.noreturn.} = raise newException(CImportError, msg)

var libLoaded = false
var resourceDir = ""

proc ensureLibclang() =
  if libLoaded: return
  if loadLibPattern(libclangName).isNil:
    fail("importing a C header needs libclang, which was not found\n" &
         "  install it (Fedora: clang-libs, Debian/Ubuntu: libclang1, Arch: clang)")
  libLoaded = true
  if findExe("clang").len > 0:   # libclang may not find its own builtin headers (stddef.h)
    try: resourceDir = execProcess("clang", args = ["-print-resource-dir"], options = {poUsePath}).strip()
    except OSError: discard

# ----------------------------------------------------------------- types

const cIntNames = {
  4: ("char", true), 13: ("char", true), 14: ("signed char", true), 5: ("unsigned char", false),
  16: ("short", true), 8: ("unsigned short", false), 17: ("int", true), 9: ("unsigned int", false),
  18: ("long", true), 10: ("unsigned long", false), 19: ("long long", true),
  11: ("unsigned long long", false)}.toTable

proc stdintType(h: Header, name: string): Ty =
  case name
  of "int8_t": intTy(8, true)
  of "int16_t": intTy(16, true)
  of "int32_t": intTy(32, true)
  of "int64_t": intTy(64, true)
  of "uint8_t": intTy(8, false)
  of "uint16_t": intTy(16, false)
  of "uint32_t": intTy(32, false)
  of "uint64_t": intTy(64, false)
  of "size_t", "__size_t": sizeTy(h.target)
  else: nil

proc cvt(h: Header, t: CXType, hint = ""): Ty

proc fnTy(h: Header, ft: CXType): Ty =
  if ft.kind != 111: fail("a function declared without a prototype `f()` is not supported")
  result = Ty(kind: tyFn, ret: cvt(h, clang_getResultType(ft)),
              variadic: clang_isFunctionTypeVariadic(ft) != 0)
  for i in 0 ..< clang_getNumArgTypes(ft):
    let at = clang_getArgType(ft, i.cuint)
    result.params.add cvt(h, at)
    # remember C's own spelling of pointer parameters with a `const` inside (`const char **`), so
    # the call can cast to exactly that: C rejects `char **` for it, texel drops `const`
    let sp = spell(clang_getTypeSpelling(at))
    result.pspell.add (if result.params[^1].kind == tyPtr and sp.contains("const"): sp else: "")

type FieldAcc = object
  h: Header
  ok: bool
  fields: seq[Field]

proc fieldVisitor(c, parent: CXCursor, data: pointer): cint {.cdecl.} =
  let acc = cast[ptr FieldAcc](data)
  if clang_getCursorKind(c) != ckField:
    # anonymous struct/union members, static asserts, ...: fields we cannot list
    if clang_getCursorKind(c) in [ckStruct, ckUnion] and clang_Cursor_isAnonymous(c) != 0:
      acc.ok = false
    return visitContinue
  if acc.ok:
    try:
      if clang_Cursor_isBitField(c) != 0: acc.ok = false
      else: acc.fields.add (spell(clang_getCursorSpelling(c)), cvt(acc.h, clang_getCursorType(c)))
    except CImportError: acc.ok = false
  visitContinue

proc recordTy(h: Header, t: CXType, hint: string): Ty =
  let decl = clang_getTypeDeclaration(t)
  let anon = clang_Cursor_isAnonymous(decl) != 0
  let canon = spell(clang_getTypeSpelling(clang_getCanonicalType(t)))
  let key = if anon: "anon:" & hint & ":" & canon else: canon
  if key in h.records: return h.records[key]
  let tag = spell(clang_getCursorSpelling(decl))
  let isUnion = clang_getCursorKind(decl) == ckUnion
  # `struct tm` for a tagged record; the typedef name for `typedef struct {...} div_t`
  let sp = spell(clang_getTypeSpelling(t))
  var cname = hint            # `typedef struct {...} div_t` is only reachable by its typedef name
  if tag != hint and (sp.startsWith("struct ") or sp.startsWith("union ")) and
     not sp.contains("unnamed") and not sp.contains("anonymous"):
    cname = sp
  if cname.len == 0: fail("an anonymous C struct without a typedef name cannot be used")
  result = Ty(kind: tyStruct, sname: (if hint.len > 0: hint else: tag), cname: cname)
  h.records[key] = result
  if isUnion or clang_Type_getSizeOf(t) < 0:
    result.opaque = true
    return
  var acc = FieldAcc(h: h, ok: true)
  discard clang_visitChildren(decl, fieldVisitor, addr acc)
  if acc.ok and acc.fields.len > 0: result.fields = acc.fields
  else: result.opaque = true

proc cvt(h: Header, t: CXType, hint = ""): Ty =
  case t.kind
  of 2: result = tVoid
  of 3: result = tBool
  of 4, 5, 8, 9, 10, 11, 13, 14, 16, 17, 18, 19:
    let (name, signed) = cIntNames[t.kind]
    # C's short, unsigned short, int and unsigned int are the same type as int16_t, uint16_t, int32_t and uint32_t on every target we
    # build for (rt.h asserts it), so they are those types; the others (char, long, long long, ...) differ per target and stay distinct
    let same = t.kind in [16, 8, 17, 9]
    result = Ty(kind: tyInt, bits: int(clang_Type_getSizeOf(t)) * 8, signed: signed, cname: (if same: "" else: name))
  of 21: result = tF32
  of 22: result = tF64
  of 101:
    let p = clang_getPointeeType(t)
    let pc = clang_getCanonicalType(p)
    if pc.kind == 111 or pc.kind == 110:
      result = fnTy(h, pc)
      result.cname = spell(clang_getTypeSpelling(t))   # exact C spelling, with its `const`s
    else: result = ptrTo(cvt(h, p))
  of 119: result = cvt(h, clang_Type_getNamedType(t), hint)
  of 107:
    let decl = clang_getTypeDeclaration(t)
    let name = spell(clang_getCursorSpelling(decl))
    let known = stdintType(h, name)
    if not known.isNil: return known
    var under = clang_getTypedefDeclUnderlyingType(decl)
    if under.kind == 119: under = clang_Type_getNamedType(under)
    if under.kind == 105: result = recordTy(h, under, name)
    else:
      result = cvt(h, under, name)
      if result.kind == tyFn: result.cname = name
  of 105: result = recordTy(h, t, hint)
  of 106: result = cvt(h, clang_getEnumDeclIntegerType(clang_getTypeDeclaration(t)))
  of 111: fail("a bare function type is not supported here")
  else:
    let named = stdintType(h, spell(clang_getTypeSpelling(t)))   # e.g. size_t behind an attribute
    if not named.isNil: return named
    let canon = clang_getCanonicalType(t)      # sugar libclang does not expose: look through it
    if canon.kind != t.kind: return cvt(h, canon, hint)
    fail("the C type `" & spell(clang_getTypeSpelling(t)) & "` is not supported yet")

# -------------------------------------------------------------- macros

proc macroTokens(h: Header, c: CXCursor): seq[string] =
  var toks: ptr CXToken
  var n: cuint
  clang_tokenize(h.tu, clang_getCursorExtent(c), addr toks, addr n)
  let arr = cast[ptr UncheckedArray[CXToken]](toks)
  for i in 1 ..< int(n):   # token 0 is the macro's own name
    result.add spell(clang_getTokenSpelling(h.tu, arr[i]))
  if n > 0: clang_disposeTokens(h.tu, toks, n)

type ConstVal = object
  isFloat: bool
  i: int64
  f: float

proc constOf(h: Header, name: string): ConstVal

proc evalTokens(h: Header, toks: seq[string]): ConstVal =
  var pos = 0
  proc peek(): string = (if pos < toks.len: toks[pos] else: "")
  proc primary(): ConstVal
  proc binary(level: int): ConstVal
  const levels = [@["|"], @["^"], @["&"], @["<<", ">>"], @["+", "-"], @["*", "/", "%"]]
  proc primary(): ConstVal =
    let t = peek()
    if t == "": fail("incomplete constant expression")
    inc pos
    if t == "(":
      result = binary(0)
      if peek() != ")": fail("unbalanced parentheses")
      inc pos
    elif t == "-": result = primary(); result.i = -result.i; result.f = -result.f
    elif t == "+": result = primary()
    elif t == "~": result = primary(); result.i = not result.i
    elif t[0].isDigit:
      var s = t
      let hex = s.len > 1 and s[1] in {'x', 'X'}
      while s.len > 1 and s[^1] in {'u', 'U', 'l', 'L'}: s.setLen(s.len - 1)
      if not hex and (s.contains('.') or s.contains({'e', 'E'})):
        if s[^1] in {'f', 'F'}: s.setLen(s.len - 1)
        result = ConstVal(isFloat: true, f: parseFloat(s))
      else:
        try:
          if hex: result = ConstVal(i: cast[int64](fromHex[uint64](s)))
          elif s.len > 1 and s[0] == '0': result = ConstVal(i: int64(parseOctInt(s)))
          else: result = ConstVal(i: int64(parseBiggestUInt(s)))
        except ValueError: fail("`" & t & "` is not a number")
    elif t[0].isAlphaAscii or t[0] == '_': result = constOf(h, t)
    else: fail("`" & t & "` is not supported in a constant")
  proc binary(level: int): ConstVal =
    if level >= levels.len: return primary()
    result = binary(level + 1)
    while peek() in levels[level]:
      let op = peek()
      inc pos
      let r = binary(level + 1)
      if result.isFloat or r.isFloat: fail("float arithmetic in a constant is not supported")
      case op
      of "|": result.i = result.i or r.i
      of "^": result.i = result.i xor r.i
      of "&": result.i = result.i and r.i
      of "<<": result.i = result.i shl r.i
      of ">>": result.i = result.i shr r.i
      of "+": result.i = result.i + r.i
      of "-": result.i = result.i - r.i
      of "*": result.i = result.i * r.i
      of "/":
        if r.i == 0: fail("division by zero in a constant")
        result.i = result.i div r.i
      else:
        if r.i == 0: fail("division by zero in a constant")
        result.i = result.i mod r.i
  result = binary(0)
  if pos != toks.len: fail("this macro is not a simple constant")

proc constOf(h: Header, name: string): ConstVal =
  if name in h.consts: return ConstVal(i: int64(clang_getEnumConstantDeclValue(h.consts[name])))
  if name in h.macros:
    if h.macroDepth > 20: fail("macros refer to each other in a loop")
    inc h.macroDepth
    defer: dec h.macroDepth
    return evalTokens(h, macroTokens(h, h.macros[name]))
  fail("`" & name & "` is not a constant")

# ---------------------------------------------------------------- header

proc indexVisitor(c, parent: CXCursor, data: pointer): cint {.cdecl.} =
  let h = cast[Header](data)
  let k = clang_getCursorKind(c)
  let name = spell(clang_getCursorSpelling(c))
  if name.len == 0: return visitContinue
  case k
  of ckFunction: discard h.funcs.hasKeyOrPut(name, c)
  of ckVar: discard h.vars.hasKeyOrPut(name, c)
  of ckTypedef: h.types[name] = c
  of ckStruct, ckUnion, ckEnum: discard h.types.hasKeyOrPut(name, c)
  of ckMacroDef:
    if clang_Cursor_isMacroFunctionLike(c) == 0: discard h.macros.hasKeyOrPut(name, c)
  else: discard
  if k == ckEnum:
    proc enumConsts(c, parent: CXCursor, data: pointer): cint {.cdecl.} =
      let h = cast[Header](data)
      if clang_getCursorKind(c) == ckEnumConst: h.consts[spell(clang_getCursorSpelling(c))] = c
      visitContinue
    discard clang_visitChildren(c, enumConsts, data)
  visitContinue

proc openHeader*(name: string, quoted: bool, includeDirs: seq[string], target: Target,
                 cflags: seq[string] = @[]): Header =
  ## Parse `#include <name>` (or "name") and index its declarations.
  ensureLibclang()
  let idx = clang_createIndex(0, 0)
  # the same language mode as the final compile, or the header would declare other things
  var args = @["-x", "c", "-std=c11"] & cflags
  if resourceDir.len > 0: args.add ["-resource-dir", resourceDir]
  for d in includeDirs: args.add ["-I", d]
  var cargs = allocCStringArray(args)
  defer: deallocCStringArray(cargs)
  let src = "#include " & (if quoted: "\"" & name & "\"" else: "<" & name & ">") & "\n"
  var unsaved = CXUnsavedFile(filename: "texel_import.c", contents: src.cstring, length: culong(src.len))
  # 0x01 = keep macro definitions, 0x40 = skip function bodies
  let tu = clang_parseTranslationUnit(idx, "texel_import.c", cargs, cint(args.len), addr unsaved, 1, 0x41)
  if tu.isNil: fail("libclang could not read " & name)
  for i in 0 ..< clang_getNumDiagnostics(tu):
    let d = clang_getDiagnostic(tu, i)
    if clang_getDiagnosticSeverity(d) >= 3:
      fail("while reading " & name & ": " & spell(clang_formatDiagnostic(d, 0)))
  result = Header(name: name, target: target, tu: tu)
  discard clang_visitChildren(clang_getTranslationUnitCursor(tu), indexVisitor, cast[pointer](result))

proc member*(h: Header, name: string): CMember =
  ## What `ns.name` means. Raises CImportError when the header has no such name or
  ## the declaration uses something texel cannot express.
  if name in h.funcs:
    return CMember(kind: cmFunc, ty: fnTy(h, clang_getCursorType(h.funcs[name])))
  if name in h.vars:
    return CMember(kind: cmVar, ty: cvt(h, clang_getCursorType(h.vars[name])))
  if name in h.consts or name in h.macros:
    let v = constOf(h, name)
    return (if v.isFloat: CMember(kind: cmFloat, fval: v.f) else: CMember(kind: cmInt, ival: v.i))
  fail("`" & name & "` is not declared by " & h.name)

proc typeNamed*(h: Header, name: string): Ty =
  ## The C type called `name` (a typedef, or a struct/union/enum tag); nil if there is none.
  if name notin h.types: return nil
  let c = h.types[name]
  case clang_getCursorKind(c)
  of ckTypedef: cvt(h, clang_getCursorType(c))
  of ckEnum: cvt(h, clang_getEnumDeclIntegerType(c))
  else: recordTy(h, clang_getCursorType(c), "")

proc cTypeNamed*(target: Target, name: string): Ty =
  ## The `c.<name>` types of the `c` namespace; nil if `name` is not one.
  proc ci(bits: int, signed: bool, cname: string): Ty =
    Ty(kind: tyInt, bits: bits, signed: signed, cname: cname)
  let longBits = if target.ptrBits == 64 and not target.llp64: 64 else: 32
  case name
  of "char": ci(8, true, "char")
  of "schar": ci(8, true, "signed char")
  of "uchar": ci(8, false, "unsigned char")
  of "short": ci(16, true, "")
  of "ushort": ci(16, false, "")
  of "int": ci(32, true, "")
  of "uint": ci(32, false, "")
  of "long": ci(longBits, true, "long")
  of "ulong": ci(longBits, false, "unsigned long")
  of "longlong": ci(64, true, "long long")
  of "ulonglong": ci(64, false, "unsigned long long")
  of "void": tVoid
  else: nil
