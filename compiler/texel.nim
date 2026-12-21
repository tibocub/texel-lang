## texel command line (bootstrap compiler, written in Nim).
##
##   texel dump FILE        syntax tree
##   texel print FILE       tree printed back as source (comments are not kept yet)
##   texel expand FILE      the program after macros ran, as source
##   texel ir FILE          core IR
##   texel emit-c FILE      C source on stdout (or -o FILE.c)
##   texel build FILE       compile to an executable (-o NAME)
##   texel run FILE         build into a temp dir and run (--interp: run it in the interpreter instead)
##   texel repl             interactive session, run by the interpreter
##   texel dbg FILE         run FILE in the interpreter under a debugger (break, step, next, print, bt, ...)
##   texel debug FILE       build with debug info and start gdb on it (pretty-printers for str and arrays)
##   texel same FILE        run FILE compiled and interpreted; exit 1 if stdout, stderr or the exit status differ
##
## build/run options: --cc CC, --sanitize, --werror, --keep-c, --no-line, -O LEVEL, -D MACRO
import std/[strtabs, os, osproc, strutils, sequtils, sets]
import ast, diag, lexer, parser, printer, ir, check, backend_c, modules, macros, vm, repl, ffi, tccjit

const rtHeader = staticRead("../runtime/rt.h")
const gdbPrinters = staticRead("../runtime/texel-gdb.py")

proc die(msg: string, code = 2) =
  stderr.writeLine "texel: " & msg
  quit code

proc readSource(path: string): string =
  try: result = readFile(path)
  except IOError: die("cannot read " & path)

var useInterpMacros = false

proc frontEnd(path: string, wantIr: bool, dirs: seq[string] = @[], cflags: seq[string] = @[]): tuple[tree: Node, prog: IProgram, sm: SourceMap]

proc parseOnly(path: string): Node =
  ## Just this file's own syntax tree: no imports, no prelude.
  let src = readSource(path)
  try: parseModule(src)
  except TexelError as e:
    stderr.writeLine render(path, src, e)
    quit 1

type Opts = object
  cc: string
  sanitize, keepC, noLine, werror, lib, debugInfo: bool
  interp, interpMacros: bool   ## run with the interpreter; run macros with it too
  jit: bool                    ## run the generated C in memory with TinyCC (optional libtcc) instead of a C compiler
  incDirs, libs, libDirs: seq[string]
  opt: string
  defines, tags: seq[string]
  output: string
  runner: string        ## `run` starts the program through this command (e.g. wine)
  rest: seq[string]

proc parseOpts(args: seq[string]): Opts =
  result.cc = getEnv("CC", "cc")
  result.opt = "1"
  var i = 0
  while i < args.len:
    let a = args[i]
    template value(): string =
      inc i
      if i >= args.len: die("option " & a & " needs a value")
      args[i]
    case a
    of "--cc": result.cc = value()
    of "--sanitize": result.sanitize = true
    of "--lib": result.lib = true
    of "--interp": result.interp = true
    of "--jit": result.jit = true
    of "--interp-macros": result.interpMacros = true
    of "--werror": result.werror = true
    of "--keep-c": result.keepC = true
    of "--no-line": result.noLine = true
    of "-O": result.opt = value()
    of "-D": result.defines.add value()
    of "--tag": result.tags.add value()
    of "-I": result.incDirs.add value()
    of "-l": result.libs.add value()
    of "-o": result.output = value()
    of "--runner": result.runner = value()
    elif a.len > 2 and a[0] == '-' and a[1] in {'l', 'I', 'L', 'D'}:       # `-lsqlite3`, as pkg-config prints them
      case a[1]
      of 'l': result.libs.add a[2 .. ^1]
      of 'I': result.incDirs.add a[2 .. ^1]
      of 'L': result.libDirs.add a[2 .. ^1]
      else: result.defines.add a[2 .. ^1]
    else: result.rest.add a
    inc i

proc clangFlags(o: Opts): seq[string] =
  ## Flags for libclang when it reads C headers: the defines, and for a cross compiler (mingw) its target and
  ## its own header directories, so the declarations are those of the system being built for.
  result = o.defines.mapIt("-D" & it)
  if "mingw" in o.cc:
    let arch = splitFile(o.cc).name.split('-')[0]
    result.add "--target=" & arch & "-w64-mingw32"
    let (txt, code) = execCmdEx(quoteShell(o.cc) & " -E -Wp,-v -x c /dev/null 2>&1")
    if code == 0:
      var inList = false
      for line in txt.splitLines:
        if line.startsWith("#include <...>"): inList = true
        elif line.startsWith("End of search"): inList = false
        elif inList and line.startsWith(" "): result.add ["-isystem", line.strip()]

proc compileC(csrc, stem: string, o: Opts, exe: string): bool =
  ## Write the generated C and the runtime header to a temp dir and invoke the C compiler.
  let dir = getTempDir() / ("texel-" & $getCurrentProcessId())
  createDir(dir)
  writeFile(dir / "rt.h", rtHeader)
  let cfile = dir / (stem & ".c")
  writeFile(cfile, csrc)
  var args = @["-std=c11", "-Wall", "-Wextra", "-pedantic", "-Wno-unused-variable", "-Wno-unused-but-set-variable", "-Wno-unused-parameter", "-O" & o.opt, "-I", dir,
               cfile, "-o", exe]
  if o.sanitize: args.add ["-fsanitize=undefined,address", "-fno-sanitize-recover=undefined"]
  if o.debugInfo: args.add ["-g", "-fno-omit-frame-pointer"]
  if o.lib: args.add ["-shared", "-fPIC", "-fvisibility=hidden"]
  if o.werror: args.add "-Werror"
  for d in o.incDirs: args.add ["-I", d]
  for d in o.libDirs: args.add "-L" & d
  for l in o.libs: args.add "-l" & l
  when not defined(windows): args.add "-lm"        # std/math; harmless otherwise
  for d in o.defines: args.add "-D" & d
  let p = startProcess(o.cc, args = args, options = {poUsePath, poParentStreams})
  let code = p.waitForExit()
  p.close()
  if o.keepC: stderr.writeLine "texel: generated C kept in " & cfile
  else: removeDir(dir)
  if code != 0:
    stderr.writeLine "texel: internal error: the generated C did not compile (exit " & $code & ")"
  code == 0

var driverWhat = ""      ## while a macro driver is being compiled: what it is for
var driverPath = ""

proc macroRunner(o: Opts): Runner =
  ## Compile and run a macro driver program; its output is what the macros printed.
  result = proc (driver, what: string): string =
    let dir = getTempDir() / ("texel-macro-" & $getCurrentProcessId())
    createDir(dir)
    driverPath = dir / "macro_driver.texel"
    writeFile(driverPath, driver)
    driverWhat = what
    let (_, prog, _) = frontEnd(driverPath, true)
    driverWhat = ""
    if o.interpMacros:
      let (code, output) = runMain(prog, @[driverPath], capture = true)
      if code != 0:
        stderr.writeLine "texel: " & what & " failed while expanding"
        quit 1
      removeDir(dir)
      return output
    var o2 = o
    o2.opt = "0"
    o2.sanitize = false
    o2.lib = false
    o2.werror = false
    let exe = dir / "driver"
    if not compileC(emitC(prog, false), "macro_driver", o2, exe):
      die("the C compiler rejected the compile-time program for " & what)
    let errFile = dir / "stderr.txt"
    let (output, code) = execCmdEx(quoteShell(exe) & " 2> " & quoteShell(errFile))
    if code != 0:
      stderr.writeLine "texel: " & what & " failed while expanding:"
      stderr.write readFile(errFile)
      quit 1
    stderr.write readFile(errFile)
    removeDir(dir)
    output

proc frontEnd(path: string, wantIr: bool, dirs: seq[string] = @[], cflags: seq[string] = @[]): tuple[tree: Node, prog: IProgram, sm: SourceMap] =
  if not fileExists(path): die("cannot read " & path)
  let sm = SourceMap()
  result.sm = sm
  try:
    result.tree = loadProgram(sm, path)
    result.tree = expandMacros(sm, result.tree, macroRunner(Opts(cc: getEnv("CC", "cc"), opt: "0", interpMacros: useInterpMacros)))
    if wantIr: result.prog = lowerModule(sm, extractFilename(path), result.tree, includeDirs = dirs, cflags = cflags)
  except TexelError as e:
    stderr.writeLine renderMap(sm, e)
    if driverWhat.len > 0:
      stderr.writeLine "texel: this is in the compile-time program for " & driverWhat & "; its source is " & driverPath
    quit 1

when isMainModule:
  let args = commandLineParams()
  if args.len >= 1 and args[0] == "repl":
    replMain()
    quit 0
  if args.len < 1: die("usage: texel dump|print|ir|emit-c|build|run FILE [options]   or   texel build [STEP]")
  if args[0] == "jit-available": quit(if jitAvailable(): 0 else: 1)     # for scripts and tests: is libtcc there?
  var cmd = args[0]
  var o = parseOpts(args[1 ..< args.len])
  # `texel build` or `texel build STEP` (no source file): run this directory's build.texel
  var scriptArgs: seq[string]
  let isScript = cmd == "build" and (o.rest.len == 0 or (o.rest.len == 1 and o.rest[0] notin ["build.texel"] and
                 not o.rest[0].endsWith(".texel") and not fileExists(o.rest[0])))
  if isScript:
    if not fileExists("build.texel"): die("error: no build.texel in " & getCurrentDir() & " (to compile a file, write `texel build FILE`)")
    scriptArgs = @[getAppFilename()] & o.rest
    cmd = "run"
  elif args.len < 2: die("usage: texel dump|print|ir|emit-c|build|run FILE [options]   or   texel build [STEP]")
  elif cmd == "run" and o.rest.len > 1: scriptArgs = o.rest[1 .. ^1]      # texel run FILE arg1 arg2 ...: arguments of the program
  elif o.rest.len != 1: die("expected exactly one source file")
  let path = if isScript: "build.texel" else: o.rest[0]
  let stem = splitFile(path).name
  useInterpMacros = o.interpMacros or o.interp or o.jit
  activeTags = (hostTags(o.cc, o.interp) & o.tags).toHashSet
  case cmd
  of "same":
    # the backends must agree: the same program through the C compiler, through the interpreter, and (if libtcc is
    # there) jitted by TinyCC. Everything the program prints and its exit status must match; of stderr, the last line.
    let me = getAppFilename()
    type Run = tuple[mode, so, lastErr: string, code: int]
    var runs: seq[Run]
    var modes = @[("compiled", "-O 0"), ("interpreted", "--interp")]
    if jitAvailable(): modes.add ("jitted", "--jit")
    for (name, flags) in modes:
      let errF = getTempDir() / ("texel-same-" & name & "-" & $getCurrentProcessId())
      let (so, code) = execCmdEx(quoteShell(me) & " run " & flags & " " & quoteShell(path) & " 2> " & quoteShell(errF))
      let e = readFile(errF).strip.splitLines
      removeFile(errF)
      runs.add (name, so, e[^1], code)
    var differ = false
    for r in runs[1 .. ^1]:
      if r.so != runs[0].so or r.code != runs[0].code or r.lastErr != runs[0].lastErr:
        if not differ: echo "DIFFERENT: " & path
        differ = true
        if r.so != runs[0].so:
          let a = runs[0].so.splitLines
          let b = r.so.splitLines
          for i in 0 ..< max(a.len, b.len):
            let x = if i < a.len: a[i] else: "<end>"
            let y = if i < b.len: b[i] else: "<end>"
            if x != y:
              echo "  stdout line " & $(i + 1) & ": " & runs[0].mode & " " & x.escape & " / " & r.mode & " " & y.escape
              break
        if r.code != runs[0].code: echo "  exit status: " & runs[0].mode & " " & $runs[0].code & " / " & r.mode & " " & $r.code
        if r.lastErr != runs[0].lastErr: echo "  stderr: " & runs[0].mode & " " & runs[0].lastErr.escape & " / " & r.mode & " " & r.lastErr.escape
    if differ: quit 1
    echo "same: " & path & " (" & runs.mapIt(it.mode).join(", ") & ")"
    quit 0
  of "dbg":
    # the interpreter under a debugger prompt (see docs/DEBUGGING.md)
    let r = frontEnd(path, true, @[parentDir(absolutePath(path))] & o.incDirs, clangFlags(o))
    loadLibs(o.libs, o.libDirs)
    let cerr = loadCSources(r.prog.includes, @[parentDir(absolutePath(path))] & o.incDirs, o.incDirs, o.libDirs, o.libs, o.defines)
    if cerr.len > 0: die("error: " & cerr)
    quit debugMain(r.tree, r.prog, r.sm, path, scriptArgs)
  of "layout-check":
    # the C text of FILE plus a _Static_assert for every size and offset the interpreter assumes (compiler/layout.nim)
    stdout.write emitC(frontEnd(path, true, @[parentDir(absolutePath(path))] & o.incDirs, clangFlags(o)).prog, false, false, true)
  of "dump":
    for s in parseOnly(path).kids: echo ast.dump(s)
  of "tokens":
    # the token stream of FILE, one token per line: the reference the texel-written lexer (selfhost/) must reproduce
    proc q(s: string): string =
      result = "\""
      for ch in s:
        if ch == '\\' or ch == '"': result.add '\\'; result.add ch
        elif ch == '\n': result.add "\\n"
        elif ch.ord < 32 or ch.ord >= 127: result.add "\\x" & toHex(ch.ord, 2).toLowerAscii
        else: result.add ch
      result.add '"'
    let src = readFile(path)
    try:
      for t in lex(src):
        var line = $ord(t.kind) & " " & q(t.text) & " " & $t.lo & " " & $t.hi & " " & $t.col & " " & $t.indent & " " &
                   $int(t.firstOnLine) & $int(t.spaceBefore) & $int(t.spaceAfter) & $int(t.wide)
        for p in t.parts: line.add " " & (if p.isExpr: "E" else: "T") & q(p.text) & "@" & $p.lo
        echo line
    except TexelError as e:
      echo "ERROR " & q(e.msg) & " " & $e.lo & " " & $e.hi & " " & q(e.hint)
  of "astdump":
    # the syntax tree of FILE with spans and flags, one top-level statement per line: the reference for selfhost/parser.texel
    proc q(s: string): string =
      result = "\""
      for ch in s:
        if ch == '\\' or ch == '"': result.add '\\'; result.add ch
        elif ch == '\n': result.add "\\n"
        elif ch.ord < 32 or ch.ord >= 127: result.add "\\x" & toHex(ch.ord, 2).toLowerAscii
        else: result.add ch
      result.add '"'
    proc full(n: Node): string =
      result = kindName(n.kind) & "@" & $n.lo & "-" & $n.hi & " " & q(n.text) & " f" & $(cast[int](n.flags))
      if n.tparams.len > 0: result.add " <" & n.tparams.join(",") & ">"
      if n.kids.len > 0:
        var parts: seq[string]
        for k in n.kids: parts.add full(k)
        result.add " (" & parts.join(", ") & ")"
    try:
      for s in parseModule(readFile(path)).kids: echo full(s)
    except TexelError as e:
      echo "ERROR " & q(e.msg) & " " & $e.lo & " " & $e.hi & " " & q(e.hint)
  of "print": stdout.write printNode(parseOnly(path))
  of "expand":      # your file after macros have run (what the compiler type checks)
    let (tree, _, sm) = frontEnd(path, false)
    var mine: seq[Node]
    for d in tree.kids:
      if sm.fileAt(d.lo) == 1 and d.kind != nkImportC: mine.add d     # file 0 is the prelude, 1 is yours
    stdout.write printNode(Node(kind: nkBlock, kids: mine))
  of "ir": stdout.write ir.dump(frontEnd(path, true, @[parentDir(absolutePath(path))] & o.incDirs, clangFlags(o)).prog)
  of "emit-c":
    let c = emitC(frontEnd(path, true, @[parentDir(absolutePath(path))] & o.incDirs, clangFlags(o)).prog, not o.noLine)
    if o.output.len > 0: writeFile(o.output, c) else: stdout.write c
  of "build", "run", "debug":
    let prog = frontEnd(path, true, @[parentDir(absolutePath(path))] & o.incDirs, clangFlags(o)).prog
    var hasMain = false
    var exports = 0
    for f in prog.funcs:
      if f.name == "main": hasMain = true
      if f.cname.len > 0: inc exports
    if o.lib:
      if cmd == "run": die("error: --lib builds a library; use `build --lib`")
      if exports == 0: die("error: " & path & " exports nothing: mark functions or classes with `@export`")
    elif not hasMain: die("error: " & path & " has no `main` function, so it cannot be run or built as a program")
    if o.interp:
      if cmd != "run": die("error: --interp is for `run`")
      loadLibs(o.libs, o.libDirs)
      let cerr = loadCSources(prog.includes, @[parentDir(absolutePath(path))] & o.incDirs, o.incDirs, o.libDirs, o.libs, o.defines)
      if cerr.len > 0: die("error: " & cerr)
      quit runMain(prog, @[path] & scriptArgs, leakcheck = "TX_LEAKCHECK" in o.defines).code
    let c = emitC(prog, not o.noLine, o.lib)
    o.incDirs.add parentDir(absolutePath(path))      # `import c "x.c"` is a quoted #include of the file next to the source
    if o.jit:
      if cmd != "run": die("error: --jit is for `run`")
      if o.lib: die("error: --jit runs a program; it cannot build a library")
      if not jitAvailable(): die("error: no libtcc found (build it with tools/build-libtcc.sh, or set TEXEL_LIBTCC); `texel run` without --jit uses the C compiler")
      let dir = getTempDir() / ("texel-jit-" & $getCurrentProcessId())
      createDir(dir)
      writeFile(dir / "rt.h", rtHeader)
      let code = jitRun(c, dir, o.incDirs, o.libDirs, o.libs, o.defines, @[path] & scriptArgs)
      removeDir(dir)
      quit code
    let ext = when defined(macosx): ".dylib" elif defined(windows): ".dll" else: ".so"
    let winExe = if "mingw" in o.cc or o.cc.endsWith(".exe"): ".exe" else: ""
    let exe = if cmd in ["run", "debug"]: getTempDir() / ("texel-run-" & $getCurrentProcessId() & winExe)
              elif o.output.len > 0: o.output
              elif o.lib: "lib" & stem & ext
              else: stem
    if cmd == "debug":
      o.debugInfo = true
      o.opt = "0"
    if not compileC(c, stem, o, exe): quit 3
    if cmd == "debug":
      # gdb on the compiled program: its source is your .texel file (the generated C carries `#line`), and str and
      # array values are printed as text and lists (runtime/texel-gdb.py)
      let dir = getTempDir() / ("texel-gdb-" & $getCurrentProcessId())
      createDir(dir)
      writeFile(dir / "texel-gdb.py", gdbPrinters)
      let p = startProcess("gdb", args = @["-q", "-ex", "source " & dir / "texel-gdb.py", "-ex", "directory " & parentDir(absolutePath(path)),
                                           "-ex", "set breakpoint pending on", "-ex", "set debuginfod enabled off", "-ex", "tbreak u_main", "-ex", "run", "--args", exe] & scriptArgs,
                           options = {poParentStreams, poUsePath})
      let code = p.waitForExit()
      p.close()
      removeFile(exe)
      removeDir(dir)
      quit code
    if o.lib:
      let header = parentDir(absolutePath(exe)) / (stem & ".h")
      writeFile(header, emitHeader(prog, stem))
      stderr.writeLine "texel: wrote " & exe & " and " & header
    if cmd == "run":
      # under ASan a huge allocation would abort the process; let alloc see NULL and report it
      let env = if o.sanitize: newStringTable(modeCaseSensitive) else: nil
      if o.sanitize:
        for k, v in envPairs(): env[k] = v
        let mine = getEnv("ASAN_OPTIONS")
        env["ASAN_OPTIONS"] = (if mine.len > 0: mine & ":" else: "") & "allocator_may_return_null=1"
      let p = if o.runner.len > 0: startProcess(o.runner, args = @[exe] & scriptArgs, env = env, options = {poParentStreams, poUsePath})
              else: startProcess(exe, args = scriptArgs, env = env, options = {poParentStreams})
      let code = p.waitForExit()
      p.close()
      removeFile(exe)
      quit code
  else: die("unknown command: " & cmd)
