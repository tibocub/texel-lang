## Calling C from the interpreter: thin bindings to libffi and the dynamic loader.
## Nothing here knows about texel types; `interp.nim` maps them to `ffi_type`s and marshals values.
## Needs the libffi development files to build the compiler (ffi.h) and libffi at run time.
import std/dynlib

{.passL: "-lffi".}

type
  FfiType* {.importc: "ffi_type", header: "<ffi.h>", bycopy.} = object
    size*: csize_t
    alignment*: cushort
    kind* {.importc: "type".}: cushort
    elements*: ptr UncheckedArray[ptr FfiType]
  FfiCif* {.importc: "ffi_cif", header: "<ffi.h>".} = object
  FfiClosure* {.importc: "ffi_closure", header: "<ffi.h>".} = object
  ClosureFn* = proc (cif: ptr FfiCif, ret: pointer, args: ptr UncheckedArray[pointer], user: pointer) {.cdecl.}

var
  ffiVoid* {.importc: "ffi_type_void", header: "<ffi.h>".}: FfiType
  ffiUint8* {.importc: "ffi_type_uint8", header: "<ffi.h>".}: FfiType
  ffiSint8* {.importc: "ffi_type_sint8", header: "<ffi.h>".}: FfiType
  ffiUint16* {.importc: "ffi_type_uint16", header: "<ffi.h>".}: FfiType
  ffiSint16* {.importc: "ffi_type_sint16", header: "<ffi.h>".}: FfiType
  ffiUint32* {.importc: "ffi_type_uint32", header: "<ffi.h>".}: FfiType
  ffiSint32* {.importc: "ffi_type_sint32", header: "<ffi.h>".}: FfiType
  ffiUint64* {.importc: "ffi_type_uint64", header: "<ffi.h>".}: FfiType
  ffiSint64* {.importc: "ffi_type_sint64", header: "<ffi.h>".}: FfiType
  ffiFloat* {.importc: "ffi_type_float", header: "<ffi.h>".}: FfiType
  ffiDouble* {.importc: "ffi_type_double", header: "<ffi.h>".}: FfiType
  ffiPointer* {.importc: "ffi_type_pointer", header: "<ffi.h>".}: FfiType

const ffiStruct* = 13       # FFI_TYPE_STRUCT
let ffiDefaultAbi* {.importc: "FFI_DEFAULT_ABI", header: "<ffi.h>".}: cint

proc ffi_prep_cif(cif: ptr FfiCif, abi: cint, nargs: cuint, rtype: ptr FfiType, atypes: ptr ptr FfiType): cint
  {.importc, header: "<ffi.h>".}
proc ffi_prep_cif_var(cif: ptr FfiCif, abi: cint, nfixed, ntotal: cuint, rtype: ptr FfiType, atypes: ptr ptr FfiType): cint
  {.importc, header: "<ffi.h>".}
proc ffi_call(cif: ptr FfiCif, fn: pointer, rvalue: pointer, avalue: ptr pointer) {.importc, header: "<ffi.h>".}
proc ffi_closure_alloc(size: csize_t, code: ptr pointer): pointer {.importc, header: "<ffi.h>".}
proc ffi_prep_closure_loc(closure: pointer, cif: ptr FfiCif, fn: ClosureFn, user: pointer, codeloc: pointer): cint
  {.importc, header: "<ffi.h>".}

proc callC*(fn: pointer, ret: ptr FfiType, argTypes: seq[ptr FfiType], args: seq[pointer], nfixed: int, retBuf: pointer): bool =
  ## Call `fn`. `nfixed` < 0: not variadic. False if libffi rejects the signature.
  var cif: FfiCif
  let n = argTypes.len
  let types = if n > 0: unsafeAddr argTypes[0] else: nil
  let st =
    if nfixed >= 0: ffi_prep_cif_var(addr cif, ffiDefaultAbi, cuint(nfixed), cuint(n), ret, types)
    else: ffi_prep_cif(addr cif, ffiDefaultAbi, cuint(n), ret, types)
  if st != 0: return false
  var a = args
  ffi_call(addr cif, fn, retBuf, (if n > 0: addr a[0] else: nil))
  true

proc makeCallback*(ret: ptr FfiType, argTypes: seq[ptr FfiType], fn: ClosureFn, user: pointer): pointer =
  ## A C function pointer that runs `fn(cif, ret, args, user)`; nil if libffi refuses.
  let cif = cast[ptr FfiCif](alloc0(256))           # lives as long as the process (ffi_cif is far smaller)
  let types = cast[ptr UncheckedArray[ptr FfiType]](alloc0(sizeof(pointer) * (argTypes.len + 1)))
  for i, t in argTypes: types[i] = t
  if ffi_prep_cif(cif, ffiDefaultAbi, cuint(argTypes.len), ret, addr types[0]) != 0: return nil
  var code: pointer
  let clo = ffi_closure_alloc(csize_t(sizeof(FfiClosure) + 64), addr code)
  if clo == nil: return nil
  if ffi_prep_closure_loc(clo, cif, fn, user, code) != 0: return nil
  code

var handles: seq[LibHandle]
proc loadLibs*(names, dirs: seq[string]) =
  ## `-lfoo`: try libfoo.so, then the common versioned names, in the `-L` directories first.
  for n in names:
    var found = false
    for d in dirs & @[""]:
      for suffix in ["", ".6", ".5", ".4", ".3", ".2", ".1", ".0"]:
        let path = (if d.len > 0: d & "/" else: "") & "lib" & n & ".so" & suffix
        let h = loadLib(path)
        if h != nil:
          handles.add h
          found = true
          break
      if found: break

var extraSymbols*: proc (name: string): pointer = nil     ## C compiled in this process (see tccjit.nim) is searched first

proc findSymbol*(name: string): pointer =
  if extraSymbols != nil:
    let q = extraSymbols(name)
    if q != nil: return q
  for h in handles:
    let p = symAddr(h, name)
    if p != nil: return p
  let me = loadLib()                                  # the process itself: libc and libm are in it
  if me != nil: return symAddr(me, name)
  nil
