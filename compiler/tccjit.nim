## The optional in-process C compiler: TinyCC's `libtcc`, loaded when it is there (never linked or embedded, because it
## is LGPL). `texel run --jit` compiles the generated C to memory with it and runs it. The program is the same C that
## `texel build` hands to gcc or clang, so a jitted run, a compiled run and an interpreted run must give the same output.
import std/[dynlib, os, strutils, tables, times]
import ffi

type
  TccState = pointer
  ErrFn = proc (opaque: pointer, msg: cstring) {.cdecl.}
  Api = object
    newState: proc (): TccState {.cdecl.}
    delete: proc (s: TccState) {.cdecl.}
    setLibPath: proc (s: TccState, p: cstring) {.cdecl.}
    setErr: proc (s: TccState, o: pointer, f: ErrFn) {.cdecl.}
    addInclude: proc (s: TccState, p: cstring): cint {.cdecl.}
    define: proc (s: TccState, k, v: cstring) {.cdecl.}
    setOutput: proc (s: TccState, t: cint): cint {.cdecl.}
    addLibPath: proc (s: TccState, p: cstring): cint {.cdecl.}
    addLib: proc (s: TccState, n: cstring): cint {.cdecl.}
    compile: proc (s: TccState, src: cstring): cint {.cdecl.}
    run: proc (s: TccState, argc: cint, argv: ptr cstring): cint {.cdecl.}
    addFile: proc (s: TccState, f: cstring): cint {.cdecl.}
    relocate: proc (s: TccState, p: pointer): cint {.cdecl.}   # 0.9.27 wants (s, TCC_RELOCATE_AUTO); newer ignores the 2nd
    getSymbol: proc (s: TccState, n: cstring): pointer {.cdecl.}

var api: Api
var tried = false
var loaded = false
var tccDir = ""          ## where TinyCC's own `include/` and `libtcc1.a` are, if not where libtcc was built to look

proc candidates(): seq[string] =
  let env = getEnv("TEXEL_LIBTCC")
  if env.len > 0: result.add env
  let here = getAppDir()
  for n in ["libtcc.so", "libtcc.dylib", "libtcc.dll"]: result.add here / n
  result.add ["libtcc.so.1", "libtcc.so", "libtcc.dylib", "libtcc.dll", "tcc.dll"]

proc sym[T](lib: LibHandle, name: string, target: var T): bool =
  let p = symAddr(lib, name)
  if p == nil: return false
  target = cast[T](p)
  true

proc jitAvailable*(): bool =
  ## Is a usable libtcc present? (`TEXEL_LIBTCC` names it; otherwise `libtcc.so` next to the texel binary, then the system.)
  if tried: return loaded
  tried = true
  for name in candidates():
    let lib = loadLib(name)
    if lib == nil: continue
    var ok = sym(lib, "tcc_new", api.newState)
    ok = sym(lib, "tcc_delete", api.delete) and ok
    ok = sym(lib, "tcc_set_lib_path", api.setLibPath) and ok
    ok = sym(lib, "tcc_set_error_func", api.setErr) and ok
    ok = sym(lib, "tcc_add_include_path", api.addInclude) and ok
    ok = sym(lib, "tcc_define_symbol", api.define) and ok
    ok = sym(lib, "tcc_set_output_type", api.setOutput) and ok
    ok = sym(lib, "tcc_add_library_path", api.addLibPath) and ok
    ok = sym(lib, "tcc_add_library", api.addLib) and ok
    ok = sym(lib, "tcc_compile_string", api.compile) and ok
    ok = sym(lib, "tcc_run", api.run) and ok
    ok = sym(lib, "tcc_add_file", api.addFile) and ok
    ok = sym(lib, "tcc_relocate", api.relocate) and ok
    ok = sym(lib, "tcc_get_symbol", api.getSymbol) and ok
    if ok:
      loaded = true
      # TinyCC's own headers and runtime library: next to the libtcc we found, or named by TEXEL_TCC_DIR
      tccDir = getEnv("TEXEL_TCC_DIR")
      if tccDir.len == 0 and dirExists(getAppDir() / "tcc"): tccDir = getAppDir() / "tcc"
      return true
  false

proc report(opaque: pointer, msg: cstring) {.cdecl.} =
  stderr.writeLine "texel: tcc: " & $msg

proc jitRun*(csrc, rtDir: string, incDirs, libDirs, libs, defines: seq[string], args: seq[string]): int =
  ## Compile `csrc` (which includes "rt.h" from `rtDir`) in memory and run its `main` with `args`. The program's own
  ## exit (an abort exits with 101) ends this process, as it would a compiled one. Returns main's result, or 3 if the
  ## C did not compile.
  if not jitAvailable(): raise newException(IOError, "no libtcc found: build it with tools/build-libtcc.sh, or set TEXEL_LIBTCC")
  let s = api.newState()
  if s == nil: raise newException(IOError, "tcc_new failed")
  api.setErr(s, nil, report)
  if tccDir.len > 0: api.setLibPath(s, tccDir)
  discard api.setOutput(s, 1)                       # TCC_OUTPUT_MEMORY
  discard api.addInclude(s, rtDir)
  for d in incDirs: discard api.addInclude(s, d)
  for d in libDirs: discard api.addLibPath(s, d)
  for d in defines:
    let eq = d.find('=')
    if eq < 0: api.define(s, d, "1") else: api.define(s, d[0 ..< eq], d[eq + 1 .. ^1])
  discard api.addLib(s, "m")
  for l in libs:
    if api.addLib(s, l) != 0:
      stderr.writeLine "texel: tcc could not find the library `" & l & "`"
      return 3
  if api.compile(s, csrc) != 0:
    stderr.writeLine "texel: internal error: the generated C did not compile (tcc)"
    return 3
  var cargs: seq[cstring]
  for a in args: cargs.add a.cstring
  cargs.add nil
  stdout.flushFile()
  result = int(api.run(s, cint(args.len), addr cargs[0]))
  stdout.flushFile()

# ---- C source files imported with `import c "x.c"`, for the interpreter and the REPL ----
# A compiled or jitted program just `#include`s the file. The interpreter cannot, so it compiles each such file once, in
# this process, and finds the functions by name (then calls them through libffi like any C function). A file that
# changed since it was compiled is compiled again (the REPL picks up your edits); the old code is left in memory,
# because a pointer to it may still be held, and the C file's global variables start again.
type Unit = object
  state: TccState
  mtime: Time

var units: Table[string, Unit]
var compileLog: string

proc collect(opaque: pointer, msg: cstring) {.cdecl.} =
  compileLog.add "  " & $msg & "\n"

proc symbolAddr*(name: string): pointer =
  for u in units.values:
    let p = api.getSymbol(u.state, name)
    if p != nil: return p
  nil

proc loadCSources*(includes: seq[tuple[name: string, quoted: bool]], dirs, incDirs, libDirs, libs, defines: seq[string]): string =
  ## Compile every imported `.c` file the interpreter has not got yet. Returns "" or what went wrong.
  for (name, quoted) in includes:
    if not name.endsWith(".c"): continue
    var path = ""
    for d in dirs:
      if fileExists(d / name): (path = absolutePath(d / name); break)
    if path.len == 0: return "cannot find the C file `" & name & "`"
    if not jitAvailable():
      return "importing the C file `" & name & "` in the interpreter needs libtcc (tools/build-libtcc.sh, or TEXEL_LIBTCC); " &
             "compiled (`texel run`) it needs nothing extra"
    let mt = getLastModificationTime(path)
    if path in units and units[path].mtime == mt: continue
    let s = api.newState()
    compileLog = ""
    api.setErr(s, nil, collect)
    if tccDir.len > 0: api.setLibPath(s, tccDir)
    discard api.setOutput(s, 1)
    discard api.addInclude(s, parentDir(path))
    for d in dirs & incDirs: discard api.addInclude(s, d)
    for d in libDirs: discard api.addLibPath(s, d)
    for d in defines:
      let eq = d.find('=')
      if eq < 0: api.define(s, d, "1") else: api.define(s, d[0 ..< eq], d[eq + 1 .. ^1])
    discard api.addLib(s, "m")
    for l in libs: discard api.addLib(s, l)
    if api.addFile(s, path) != 0 or api.relocate(s, cast[pointer](1)) != 0:
      return "the C file `" & name & "` did not compile:\n" & compileLog
    units[path] = Unit(state: s, mtime: mt)
  ffi.extraSymbols = symbolAddr
  ""
