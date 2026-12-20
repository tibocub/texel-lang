## The debugger's command prompt, used by `texel dbg FILE` and by the REPL (`:break`, `:debug on`).
##
## The interpreter (`interp.nim`) does the stopping: it calls `Debugger.onStop` before a statement that has a
## breakpoint, or after a `step`/`next`/`finish`, or when the program aborts. This file is what answers: it reads
## commands from stdin (so a script can be piped in) and changes the `Debugger` or shows what the stack holds.
## `print EXPR` is evaluated by the caller (`evalIn`): the front end type-checks the text against the variables of
## the selected frame and the interpreter runs it there, so `print x + 1`, `print p.y`, `print f(3)` and even
## `print x = 5` all work.
import std/[strutils, os, terminal]
import ir, interp

type DbgEnv* = ref object
  d*: Debugger
  evalIn*: proc (sel: int, src: string)                ## print what `src` gives in frame `sel` (0 = innermost), or run it
  sourceLine*: proc (file: string, line: int): string   ## "" when the text is not known
  prog*: IProgram
  mainFile*: string                                     ## `break 12` means this file's line 12

const helpText = """commands (a prefix is enough):
  break N | FILE:N | FUNC     stop at a line, or when a function is entered      delete [N]   remove one or all
  run | start                  begin (start stops at the first line of main)      info break   list breakpoints
  continue                     run to the next breakpoint
  step | next | finish         one line (into calls) | one line (over calls) | until this function returns
  backtrace | up | down | frame N      the calls in progress, and which one you look at
  locals                       parameters and variables of the selected call
  print EXPR                   evaluate in the selected call: `print n * 2`, `print p.x`, `print n = 7`
  list                         source lines around the current one
  quit"""

proc showLine(env: DbgEnv, file: string, line: int) =
  let t = env.sourceLine(file, line)
  if t.len > 0: echo align($line, 5) & " | " & t

proc location(f: FrameInfo): string = f.fn & " at " & f.file & ":" & $f.line

proc banner(env: DbgEnv, why: string) =
  let fr = dbgFrames()
  if fr.len == 0: return
  echo "[" & why & "] " & fr[0].location
  showLine(env, fr[0].file, fr[0].line)

proc breakSpec*(env: DbgEnv, arg: string): string =
  ## Add a breakpoint from `12`, `file.texel:12` or a function name; the answer says what was set.
  let d = env.d
  if arg.len == 0: return "break needs a line (`break 12`, `break file.texel:12`) or a function name"
  var file = env.mainFile
  var num = arg
  if ':' in arg:
    file = arg.rsplit(':', 1)[0]
    num = arg.rsplit(':', 1)[1]
  if num.allCharsInSet(Digits) and num.len > 0:
    d.breaks.add (file, parseInt(num))
    return "breakpoint at " & extractFilename(file) & ":" & num
  var known = false
  if env.prog != nil:
    for fn in env.prog.funcs:
      if fn.name == arg: known = true
  if not known and env.prog != nil: return "no function `" & arg & "` (and `" & arg & "` is not a line number)"
  d.fnBreaks.add arg
  "breakpoint on entering " & arg

proc commandLoop*(env: DbgEnv, why: string, running: bool): bool =
  ## Read commands until one resumes the program (true) or ends it (false).
  let d = env.d
  if running: banner(env, why)
  let tty = isatty(stdin)
  while true:
    if tty:
      stdout.write "(txdb) "
      stdout.flushFile
    var line: string
    try: line = stdin.readLine.strip
    except EOFError: return false
    if line.len == 0: continue
    let sp = line.find(' ')
    let cmd = if sp < 0: line else: line[0 ..< sp]
    let arg = if sp < 0: "" else: line[sp + 1 .. ^1].strip
    template needRunning() =
      if not running:
        echo "the program is not running (use `run` or `start`)"
        continue
    if cmd in ["help", "h", "?"]: echo helpText
    elif cmd in ["quit", "q", "exit"]: return false
    elif cmd in ["break", "b", "br"]: echo breakSpec(env, arg)
    elif cmd in ["delete", "d"]:
      if arg.len == 0:
        d.breaks.setLen(0)
        d.fnBreaks.setLen(0)
        echo "all breakpoints removed"
      else:
        var n = 0
        try: n = parseInt(arg)
        except ValueError: echo "delete takes a breakpoint number (see `info break`)"; continue
        if n >= 1 and n <= d.breaks.len: d.breaks.delete(n - 1); echo "removed " & $n
        elif n > d.breaks.len and n <= d.breaks.len + d.fnBreaks.len: d.fnBreaks.delete(n - d.breaks.len - 1); echo "removed " & $n
        else: echo "no breakpoint " & $n
    elif cmd in ["info", "i"] and (arg.startsWith("b") or arg.len == 0):
      var n = 0
      for b in d.breaks:
        inc n
        echo $n & ": " & extractFilename(b.file) & ":" & $b.line
      for f in d.fnBreaks:
        inc n
        echo $n & ": entering " & f
      if n == 0: echo "no breakpoints"
    elif cmd in ["info", "i"] and arg.startsWith("l"):
      needRunning()
      for l in dbgFrames()[d.sel].locals: echo l.name & " = " & l.text
    elif cmd in ["run", "r"]:
      if running: echo "the program is already running"; continue
      d.mode = dmRun
      return true
    elif cmd == "start":
      if running: echo "the program is already running"; continue
      d.fnBreaks.add "main"
      d.mode = dmRun
      return true
    elif cmd in ["continue", "c"]:
      needRunning()
      d.mode = dmRun
      return true
    elif cmd in ["step", "s"]:
      needRunning()
      d.mode = dmStep
      return true
    elif cmd in ["next", "n"]:
      needRunning()
      d.mode = dmNext
      d.depth = dbgFrames().len
      return true
    elif cmd in ["finish", "fin"]:
      needRunning()
      d.mode = dmFinish
      d.depth = dbgFrames().len
      return true
    elif cmd in ["backtrace", "bt", "where"]:
      needRunning()
      for i, f in dbgFrames(): echo (if i == d.sel: "* #" else: "  #") & $i & " " & f.location
    elif cmd in ["up", "down", "frame", "f"]:
      needRunning()
      let fr = dbgFrames()
      if cmd == "up": d.sel = min(d.sel + 1, fr.high)
      elif cmd == "down": d.sel = max(d.sel - 1, 0)
      elif arg.len > 0:
        try: d.sel = max(0, min(parseInt(arg), fr.high))
        except ValueError: echo "frame takes a number"; continue
      echo "#" & $d.sel & " " & fr[d.sel].location
      showLine(env, fr[d.sel].file, fr[d.sel].line)
    elif cmd in ["locals", "vars"]:
      needRunning()
      let ls = dbgFrames()[d.sel].locals
      if ls.len == 0: echo "no variables"
      for l in ls: echo l.name & " = " & l.text
    elif cmd in ["list", "l"]:
      needRunning()
      let f = dbgFrames()[d.sel]
      for n in max(1, f.line - 4) .. f.line + 4:
        let t = env.sourceLine(f.file, n)
        if t.len > 0 or n == f.line: echo (if n == f.line: "=> " else: "   ") & align($n, 4) & " | " & t
    elif cmd in ["print", "p", "eval", "e"]:
      needRunning()
      if arg.len == 0: echo "print what?"; continue
      env.evalIn(d.sel, arg)
    else: echo "unknown command `" & cmd & "` (type `help`)"

proc installStop*(env: DbgEnv) =
  ## Make the interpreter call this prompt whenever the debugger stops.
  env.d.onStop = proc (why: string): bool = commandLoop(env, why, true)
