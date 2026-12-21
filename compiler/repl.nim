## The REPL: `texel repl`. Each input is checked together with everything entered before it and run
## by the interpreter, in a frame that stays alive between inputs.
##
##   * declarations (fn, struct, class, enum, interface, const, macro, import) are kept and
##     re-checked with every input, so a later one can refer to an earlier one (and replace it)
##   * statements run as the body of a function `repl_input`; its top-level `let`/`var` stay
##     alive for the next input (see `ReplInfo` in check.nim and `runRepl` in vm.nim)
##   * a final expression is printed (`1 + 2` shows `3`); anything that cannot be printed is just run
##   * an input that fails to check or aborts changes nothing
##
## What is not here: line editing, history, completion (use `rlwrap texel repl`), and C calls
## (the interpreter cannot call C yet).
import std/[os, strutils, sequtils, terminal, sets, algorithm]
import ast, diag, parser, printer, ir, check, modules, macros, vm, dbg, tccjit

type Repl = ref object
  decls: seq[tuple[name, text: string]]   ## kept declarations, in order
  vars: seq[tuple[name: string, ty: Ty, mut: bool]]
  frame: ReplFrame
  dbg: Debugger                           ## breakpoints of the session (nil until `:break` or `:debug on`)
  env: DbgEnv
  inDebug: bool                           ## evaluating inside a stopped program: nothing is kept
  showName: string                        ## while debugging: the variable whose value `shown` takes
  shown: string
  lastSrc: string                         ## the program text built last: what `<repl>:LINE` refers to
  closures: seq[IClosure]                 ## closures made so far, and their lambdas: see ReplInfo
  lams: seq[IFunc]
  lamN: int

proc macroRunner(): Runner =
  ## Macros run in the interpreter here: no C compiler needed, and no start-up cost.
  result = proc (driver, what: string): string =
    let sm = SourceMap()
    try:
      let tree = loadProgram(sm, getCurrentDir() / "<macro>", driver)
      let prog = lowerModule(sm, "macro_driver", tree)
      let (code, output) = runMain(prog, @[], capture = true)
      if code != 0: raise newErr("the compile-time program for " & what & " failed", 0, 0)
      output
    except TexelError as e:
      raise newErr("in the compile-time program for " & what & ": " & e.msg, 0, 0, e.hint)

const declKinds = {nkFn, nkStruct, nkClass, nkEnum, nkInterface, nkMacro, nkImport, nkImportC, nkConst, nkAnnotated}
const quiet = {nkLet, nkVar, nkConst, nkAssign, nkWhile, nkFor, nkReturn, nkBreak, nkContinue, nkDefer, nkUnsafe,
               nkIf, nkMatch, nkBlock}

proc declName(n: Node): string =
  case n.kind
  of nkImport, nkImportC: "import " & n.text
  of nkConst: n.kids[0].text
  of nkAnnotated: declName(n.kids[^1])
  else: n.text

proc text(n: Node): string = printNode(Node(kind: nkBlock, kids: @[n]))

proc indented(s: string): string =
  for line in s.splitLines:
    if line.len > 0: result.add "  " & line & "\n"

proc program(r: Repl, newDecls: seq[Node], stmts: seq[Node]): string =
  ## The whole session as one source file: kept declarations (minus any this input replaces),
  ## the new ones, and the statements as `repl_input`.
  var replaced: seq[string]
  for d in newDecls: replaced.add declName(d)
  for d in r.decls:
    if d.name notin replaced: result.add d.text
  for d in newDecls: result.add text(d)
  if stmts.len > 0:
    result.add "fn repl_input()\n" & indented(printNode(Node(kind: nkBlock, kids: stmts)))

proc echoOf(e: Node): Node =
  ## `print("#{e}")`
  let interp = newNode(nkInterp, e.lo, e.hi, "", @[newNode(nkFmt, e.lo, e.hi, "", @[e])])
  newNode(nkCall, e.lo, e.hi, "", @[newNode(nkName, e.lo, e.hi, "print"), interp])

type Outcome = enum oOk, oError, oAborted

proc attempt(r: Repl, newDecls, stmts: seq[Node], quietErrors: bool): Outcome =
  let src = program(r, newDecls, stmts)
  if not r.inDebug: r.lastSrc = src
  let sm = SourceMap()
  var prog: IProgram
  let info = ReplInfo(vars: r.vars, closures: r.closures, lams: r.lams, lamN: r.lamN)
  try:
    var tree = loadProgram(sm, getCurrentDir() / "<repl>", src)
    tree = expandMacros(sm, tree, macroRunner())
    prog = lowerModule(sm, "<repl>", tree, repl = info, includeDirs = @[getCurrentDir()])
  except TexelError as e:
    if not quietErrors:
      # the position would be in the session's combined source, which the user never wrote: leave it out
      stderr.writeLine renderMap(sm, e).splitLines.filterIt(not it.strip.startsWith("--> ")).join("\n")
    return oError
  let cerr = loadCSources(prog.includes, @[getCurrentDir()], @[], @[], @[], @[])
  if cerr.len > 0:
    if not quietErrors: stderr.writeLine "error: " & cerr
    return oError
  if stmts.len > 0:
    var ok: bool
    if r.inDebug:
      let res = runReplIn(r.frame, prog, r.showName)
      ok = res.ok
      r.shown = res.shown
    else: ok = runRepl(r.frame, prog, r.dbg)
    if not ok: return oAborted
  if r.inDebug: return oOk
  # it worked: the declarations and variables are kept
  var kept: seq[tuple[name, text: string]]
  var replaced: seq[string]
  for d in newDecls: replaced.add declName(d)
  for d in r.decls:
    if d.name notin replaced: kept.add d
  for d in newDecls: kept.add (declName(d), text(d))
  r.decls = kept
  if stmts.len > 0:
    r.vars = info.vars
    r.closures = info.closures
    r.lams = info.lams
    r.lamN = info.lamN
  oOk

proc handle(r: Repl, src: string) =
  var tree: Node
  try: tree = parseModule(src)
  except TexelError as e:
    stderr.writeLine render("<repl>", src, e)
    return
  var decls, stmts: seq[Node]
  for n in tree.kids:
    if n.kind in declKinds: decls.add n else: stmts.add n
  # a final expression is printed; if that does not type check, run it plainly
  if stmts.len > 0 and stmts[^1].kind notin quiet:
    var withEcho = stmts
    withEcho[^1] = echoOf(stmts[^1])
    if attempt(r, decls, withEcho, quietErrors = true) != oError: return
  discard attempt(r, decls, stmts, quietErrors = false)

proc evalInFrame(r: Repl, sel: int, src: string) =
  ## The debugger's `print`: run `src` inside frame `sel` of the stopped program, which is not changed otherwise.
  let savedFrame = r.frame
  let savedVars = r.vars
  r.frame = dbgHandle(sel)
  r.vars = dbgLocalTypes(sel).mapIt((name: it.name, ty: it.ty, mut: true))
  r.inDebug = true
  try:
    # an expression is shown the way the debugger shows values (structs, arrays and enums included)
    var tree: Node
    try: tree = parseModule("let _dbg_value = " & src)
    except TexelError: tree = nil
    var done = false
    if tree != nil and tree.kids.len == 1 and tree.kids[0].kind == nkLet:
      r.showName = "_dbg_value"
      r.shown = ""
      if attempt(r, @[], tree.kids, quietErrors = true) == oOk and r.shown.len > 0:
        echo r.shown
        done = true
      r.showName = ""
    if not done: r.handle(src)
  finally:
    r.inDebug = false
    r.frame = savedFrame
    r.vars = savedVars

proc ensureDbg(r: Repl) =
  if r.dbg != nil: return
  r.dbg = Debugger(mode: dmRun)
  r.env = DbgEnv(d: r.dbg, mainFile: "<repl>",
                 evalIn: proc (sel: int, src: string) = r.evalInFrame(sel, src),
                 sourceLine: proc (file: string, line: int): string =
                   let ls = r.lastSrc.splitLines
                   if file == "<repl>" and line >= 1 and line <= ls.len: ls[line - 1] else: "")
  installStop(r.env)

proc debugMain*(tree: Node, prog: IProgram, sm: SourceMap, path: string, args: seq[string]): int =
  ## `texel dbg FILE`: the program, run by the interpreter under a debugger prompt.
  let r = Repl(frame: newReplFrame())
  for n in tree.kids:
    if n.kind in declKinds: r.decls.add (declName(n), text(n))
  let d = Debugger(mode: dmRun, stopAtAbort: true)
  r.dbg = d
  r.env = DbgEnv(d: d, prog: prog, mainFile: extractFilename(path),
                 evalIn: proc (sel: int, src: string) = r.evalInFrame(sel, src),
                 sourceLine: proc (file: string, line: int): string =
                   for f in sm.files:
                     if extractFilename(f.name) == extractFilename(file) or extractFilename(f.shown) == extractFilename(file):
                       let ls = f.src.splitLines
                       if line >= 1 and line <= ls.len: return ls[line - 1]
                   "")
  installStop(r.env)
  echo "texel debugger: `help` lists the commands; `run` starts the program, `start` stops at the first line of main"
  if not commandLoop(r.env, "", running = false): return 0
  result = runMain(prog, @[path] & args, dbg = d).code
  if not d.quit: echo "[the program exited with status " & $result & "]"

proc opensBlock(src: string): bool =
  ## Does the first line start something that normally has an indented body (`class P`, `for ...`)?
  ## Such an input is complete only at an empty line, because the header alone also parses.
  let first = src.splitLines[0].strip
  let word = first.split({' ', '(', '['})[0]
  if word in ["if", "while", "for", "match", "class", "struct", "enum", "interface", "macro", "unsafe", "do", "quote"]: return true
  word == "fn" and not first.contains(" = ")

proc incomplete(src: string): bool =
  ## Does the input stop where more is expected (an indented block, an open bracket)?
  try:
    discard parseModule(src)
    false
  except TexelError as e:
    e.lo >= src.strip(leading = false).len - 1 or e.msg.startsWith("expected an indented block")

const help = """commands:  :help  :vars  :reset  :quit  :break NAME  :breaks  :delete  :debug on|off
Enter statements, declarations or expressions. A block continues on the following lines;
an empty line ends it. `x` and `y` declared with let/var stay available in later inputs."""

proc replMain*() =
  activeTags = hostTags("cc", true).toHashSet
  let tty = isatty(stdin)
  let r = Repl(frame: newReplFrame())
  if tty: echo "texel repl (interpreter). :help for help, :quit or Ctrl-D to leave."
  var buf = ""
  while true:
    if tty:
      stdout.write (if buf.len == 0: "texel> " else: "  ...> ")
      stdout.flushFile
    var line: string
    try: line = stdin.readLine
    except EOFError: break
    if buf.len == 0:
      case line.strip
      of ":quit", ":q", ":exit": break
      of ":help", ":h": echo help; continue
      of ":reset":
        r.decls = @[]
        r.vars = @[]
        r.closures = @[]
        r.lams = @[]
        r.lamN = 0
        r.frame = newReplFrame()
        continue
      of ":breaks", ":delete":
        if r.dbg == nil: echo "no breakpoints"
        elif line.strip == ":delete":
          r.dbg.fnBreaks.setLen(0)
          echo "all breakpoints removed"
        else:
          for f in r.dbg.fnBreaks: echo "entering " & f
          if r.dbg.fnBreaks.len == 0: echo "no breakpoints"
        continue
      of ":debug on", ":debug off":
        r.ensureDbg()
        r.dbg.stopAtAbort = line.strip.endsWith("on")
        echo "stopping at aborts: " & (if r.dbg.stopAtAbort: "on" else: "off")
        continue
      of ":vars":
        for v in r.vars.sortedByIt(it.name): echo v.name & ": " & v.ty.name & (if v.mut: "" else: "  (let)")   # by name: the scope order is not meaningful
        continue
      of "": continue
      else:
        if line.strip.startsWith(":break "):
          r.ensureDbg()
          echo breakSpec(r.env, line.strip[7 .. ^1].strip)
          continue
    buf.add line & "\n"
    # a blank line ends a block; otherwise keep reading while the input is cut off
    if line.strip.len > 0 and (opensBlock(buf) or incomplete(buf)): continue
    r.handle buf
    buf = ""
  if buf.strip.len > 0: r.handle buf
