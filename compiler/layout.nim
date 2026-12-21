## Where every texel value lives in memory: the sizes, alignments and field offsets that the C compiler gives the structs
## the C backend writes. The interpreter keeps its values in memory laid out exactly like this, so a struct, an array or an
## object means the same bytes to the interpreter, to compiled code, to a jitted C file and to a C library, with no copying
## in between. `texel layout-check` has the C compiler verify every number here against the real C for a program
## (`_Static_assert`s from backend_c.emitLayoutChecks), and tests/layout.sh runs that over the whole test corpus.
## Only `ir` is imported, as for any backend.
import std/tables
import ir

const ptrSize* = 8        ## 64-bit targets; a 32-bit target would make this a field of Target (not done)

type
  Layout* = object
    size*, align*: int
    offsets*: seq[int]      ## struct/class: the offset of each field of `fieldList` (inherited ones first);
                            ## data enum: the offset of the union (index 0)

proc alignUp*(n, a: int): int = (n + a - 1) div a * a

var cache: Table[string, Layout]

proc layoutOf*(t: Ty): Layout
proc instanceLayout*(t: Ty): Layout

proc scalar(n: int): Layout = Layout(size: n, align: n)

proc structOf(fields: seq[Ty], start = 0, startAlign = 1): Layout =
  ## Members in order, each at the next multiple of its alignment; the size is padded to the largest alignment.
  var off = start
  result.align = startAlign
  for ft in fields:
    let l = layoutOf(ft)
    off = alignUp(off, l.align)
    result.offsets.add off
    off += l.size
    result.align = max(result.align, l.align)
  result.size = alignUp(off, result.align)

proc layoutOf*(t: Ty): Layout =
  case t.kind
  of tyVoid: return Layout(size: 0, align: 1)
  of tyBool: return scalar(1)
  of tyInt: return scalar(if t.sizeT: ptrSize else: t.bits div 8)
  of tyFloat: return scalar(t.bits div 8)
  of tyStr: return Layout(size: 3 * ptrSize, align: ptrSize)        # tx_str { const char *p; size_t n; tx_obj *own; }
  of tyStruct, tyEnum:
    discard
  else: return scalar(ptrSize)            # pointers, class and array references, closures, weak, own, function pointers
  let key = t.sname & "/" & $t.kind
  if key in cache: return cache[key]
  case t.kind
  of tyStruct:
    var fts: seq[Ty]
    for f in t.fields: fts.add f.ty
    result = structOf(fts)
    if t.fields.len == 0: result = Layout(size: 1, align: 1)         # C has no empty struct; an opaque C struct has no known size
  of tyEnum:
    if isPlainEnum(t): result = scalar(4)
    else:
      # struct { int32_t tag; union { struct { ... } v_A; ... } u; }
      var uAlign = 1
      var uSize = 0
      for v in t.variants:
        if v.fields.len == 0: continue
        var fts: seq[Ty]
        for f in v.fields: fts.add f.ty
        let l = structOf(fts)
        uAlign = max(uAlign, l.align)
        uSize = max(uSize, l.size)
      uSize = alignUp(uSize, uAlign)
      let uOff = alignUp(4, uAlign)
      let al = max(4, uAlign)
      result = Layout(size: alignUp(uOff + uSize, al), align: al, offsets: @[uOff])
  else: discard
  cache[key] = result

proc instanceLayout*(t: Ty): Layout =
  ## The object a class reference points to (a class value itself is only a pointer, see `layoutOf`).
  let p = plainClass(t)
  let key = p.sname & "/instance"
  if key in cache: return cache[key]
  block:
    # tx_obj { int32_t rc; int32_t weak; void (*drop)(void *); } first (as `tx_hdr`, or the base class's whole struct as `tx_base`)
    var start = 2 * ptrSize
    var al = ptrSize
    var offs: seq[int]
    if not p.super.isNil:
      let b = instanceLayout(p.super)
      start = b.size
      al = b.align
      offs = b.offsets
    var fts: seq[Ty]
    for f in p.fields: fts.add f.ty
    let own = structOf(fts, start, al)
    result = Layout(size: own.size, align: own.align, offsets: offs & own.offsets)
  cache[key] = result

proc fieldOffset*(t: Ty, idx: int): int = (if t.kind == tyClass: instanceLayout(t) else: layoutOf(t)).offsets[idx]

proc variantFieldOffset*(t: Ty, variant, field: int): int =
  ## Offset of a payload field inside a data enum value (the union starts at `layoutOf(t).offsets[0]`).
  var fts: seq[Ty]
  for f in t.variants[variant].fields: fts.add f.ty
  layoutOf(t).offsets[0] + structOf(fts).offsets[field]

# Counted objects: the header every class, array and closure starts with.
const
  objRc* = 0                ## int32_t
  objWeak* = 4              ## int32_t
  objDrop* = 8              ## void (*)(void *)
  objHeader* = 16
  # an array is `struct { tx_obj tx_hdr; size_t len, cap; T *data; }`
  arrLen* = 16
  arrCap* = 24
  arrData* = 32
  arrSize* = 40
  # a closure environment is `{ tx_clo base (tx_obj + fn); captured values... }`
  cloFn* = 16
  cloHeader* = 24

proc closureLayout*(captures: seq[Field]): Layout =
  ## `typedef struct tx_env_N { tx_clo base; T0 c0; T1 c1; ... }`
  var fts: seq[Ty]
  for f in captures: fts.add f.ty
  structOf(fts, cloHeader, ptrSize)
