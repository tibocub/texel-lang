## Compile and run every test program with every C compiler configuration and
## compare the result with the directives in the file's leading comments:
##   # expect: LINE          one line of stdout, in order (all of them, nothing more)
##   # expect-exit: N        exit status (default 0)
##   # expect-stderr: TEXT   stderr must contain TEXT
##   # interp-only: yes     run on the interpreter only (it checks something the C build leaves to the sanitizers)
##   # expect-error: TEXT    the COMPILER must fail (status 1) with TEXT in its message
##   # needs: threads       real OS threads: not run by the interpreter, the JIT (no thread-local storage) or the mingw configurations
##   # needs: posix         POSIX calls (symbolic links, user ids): not run by the mingw or emscripten configurations
##   # needs: windows       Windows paths and calls: run only by the mingw configurations
##   programs in tests/texelc/ use features only the compiler written in texel has (the Nim one is frozen): they run in its configurations only
## Usage: programs [--quick] FILE...
import std/[os, osproc, strutils, sequtils]

type Config = tuple[name, cc: string, flags: seq[string]]

let texel = getAppDir() / "texel"
var configs: seq[Config] = @[
  ("gcc -O0 +ubsan/asan +leakcheck", "gcc", @["-O", "0", "--sanitize", "--werror", "-D", "TX_LEAKCHECK"]),
  ("gcc -O2 portable +leakcheck", "gcc", @["-O", "2", "-D", "TX_PORTABLE", "--werror", "-D", "TX_LEAKCHECK"]),
]
# Windows: cross-compile with mingw and run under wine (first wine start can take minutes)
let mingw = "x86_64-w64-mingw32-gcc"
# opt in with TEXEL_WINDOWS=1: about 4 minutes, mostly wine starting for every program
let windows = getEnv("TEXEL_WINDOWS") == "1" and findExe(mingw).len > 0 and findExe("wine").len > 0
# WebAssembly: emscripten's emcc, run by node (emcc is slow to start, so this is opt-in too: TEXEL_WASM=1, with emcc on the PATH or EMSDK set)
let emcc = if findExe("emcc").len > 0: "emcc" elif getEnv("EMSDK").len > 0: getEnv("EMSDK") / "upstream/emscripten/emcc" else: ""
let wasm = getEnv("TEXEL_WASM") == "1" and emcc.len > 0 and findExe("node").len > 0
let wasmFlags = @["-O", "1", "--werror", "-D", "TX_LEAKCHECK", "--runner", "node"]
let winFlags = @["-O", "1", "--werror", "-D", "TX_LEAKCHECK", "-D", "_USE_MATH_DEFINES", "--runner", "wine"]
if windows:
  configs.add ("mingw -O1 under wine +leakcheck", mingw, winFlags)
# the interpreter runs the same programs and must give the same answers (it is the other backend)
configs.add ("interpreter +leakcheck", "interp", @["-D", "TX_LEAKCHECK"])
# ... and so must the interpreter written in texel, run by the compiler written in texel (build/texelc, see tests/bootstrap.sh)
let texelc = getAppDir() / "texelc"
if fileExists(texelc):
  configs.add ("texel interpreter (texelc) +leakcheck", "tinterp", @["-D", "TX_LEAKCHECK"])
  configs.add ("texel interpreter (texelc) +leakcheck +opt", "tinterp", @["-D", "TX_LEAKCHECK", "--opt"])
# the compiler written in texel drives the C compiler too ("texelc:" in front of the compiler name selects it): its own host tags, header flags, runner
if fileExists(texelc):
  configs.add ("texelc: gcc -O0 +ubsan/asan +leakcheck", "texelc:gcc", @["-O", "0", "--sanitize", "--werror", "-D", "TX_LEAKCHECK"])
  # the same with the IR optimizer on (--opt, off by default): a wrong elision shows up as a leak or a use-after-free
  configs.add ("texelc: gcc -O0 +ubsan/asan +leakcheck +opt", "texelc:gcc", @["-O", "0", "--sanitize", "--werror", "-D", "TX_LEAKCHECK", "--opt"])
  if windows:
    configs.add ("texelc: mingw -O1 under wine +leakcheck", "texelc:" & mingw, winFlags)
  if wasm:
    configs.add ("texelc: emcc wasm32 -O1 under node +leakcheck", "texelc:" & emcc, wasmFlags)
# the third way to run it: TinyCC compiles the generated C in memory (only if libtcc is there: tools/build-libtcc.sh)
let jitThere = execCmdEx(quoteShell(texel) & " jit-available").exitCode == 0
if jitThere:
  configs.add ("tcc jit +leakcheck", "jit", @["-D", "TX_LEAKCHECK"])
  if fileExists(texelc):
    configs.add ("tcc jit (texelc) +leakcheck", "tjit", @["-D", "TX_LEAKCHECK"])
if findExe("clang").len > 0:
  configs.add ("clang -O1 +ubsan/asan", "clang", @["-O", "1", "--sanitize", "--werror"])

var files: seq[string]
var quick = false
var only = ""
for a in commandLineParams():
  if a == "--quick": quick = true
  elif a.startsWith("--only="): only = a[7 .. ^1]
  else: files.add a
if only.len > 0: configs = configs.filterIt(it.cc == only)
if quick: configs = configs.filterIt(it.cc == "gcc")[0 .. 0]
putEnv("WINEDEBUG", "-all")
putEnv("WINEDLLOVERRIDES", "mscoree,mshtml=")

var failures = 0
var checks = 0
let tmp = getTempDir() / ("texel-tests-" & $getCurrentProcessId())
createDir(tmp)

proc run(cmd: string): tuple[so, se: string, code: int] =
  let errFile = tmp / "stderr.txt"
  let (o, code) = execCmdEx(cmd & " 2> " & quoteShell(errFile))
  (o, (if fileExists(errFile): readFile(errFile) else: ""), code)

for path in files:
  var expectOut: seq[string]
  var expectExit = 0
  var interpOnly = false
  var needsThreads = false
  var needsPosix = false
  var needsWindows = false
  let texelcOnly = path.parentDir.splitPath.tail == "texelc"
  var expectErr, expectCompileErr: seq[string]
  var extraFlags: seq[string]
  for line in lines(path):
    if not line.startsWith("#"): break
    let t = line[1 .. ^1].strip()
    if t.startsWith("expect:"):
      var v = line[line.find("expect:") + 7 .. ^1]
      if v.startsWith(" "): v = v[1 .. ^1]
      expectOut.add v
    elif t.startsWith("expect-exit:"): expectExit = parseInt(t[12 .. ^1].strip())
    elif t.startsWith("expect-stderr:"): expectErr.add t[14 .. ^1].strip()
    elif t.startsWith("interp-only:"): interpOnly = true
    elif t.startsWith("needs:") and "threads" in t: needsThreads = true
    elif t.startsWith("needs:") and "posix" in t: needsPosix = true
    elif t.startsWith("needs:") and "windows" in t: needsWindows = true
    elif t.startsWith("flags:"): extraFlags = t[6 .. ^1].strip().splitWhitespace()
    elif t.startsWith("expect-error:"): expectCompileErr.add t[13 .. ^1].strip()
  let shownName = path.splitFile.name
  # compile-error programs only need the compiler front end, once
  if expectCompileErr.len > 0:
    inc checks
    let r = run(quoteShell(if texelcOnly: texelc else: texel) & " ir " & extraFlags.mapIt(quoteShell(it)).join(" ") & " " & quoteShell(path))
    var bad = ""
    if r.code != 1: bad = "expected the compiler to reject it (status 1), got " & $r.code
    for e in expectCompileErr:
      if e notin r.se: bad = "message lacks \"" & e & "\":\n" & r.se
    if bad.len > 0:
      inc failures
      echo "FAIL ", shownName, ": ", bad
    continue
  for cfg in configs:
    if interpOnly and cfg.cc notin ["interp", "tinterp"]: continue
    if needsWindows and not cfg.cc.contains("mingw"): continue
    if needsPosix and (cfg.cc.contains("mingw") or cfg.cc.contains("emcc")): continue
    if needsThreads and (cfg.cc in ["interp", "tinterp", "jit", "tjit"] or cfg.cc.contains("mingw") or cfg.cc.contains("emcc")): continue
    if texelcOnly and not (cfg.cc in ["tinterp", "tjit"] or cfg.cc.startsWith("texelc:")): continue
    # a C source file imported into the interpreter is compiled with TinyCC
    if cfg.cc == "interp" and not jitThere and readFile(path).contains(".c\" as"): continue
    if cfg.cc == "tinterp" and not jitThere and readFile(path).contains(".c\" as"): continue   # C sources need libtcc under --interp
    # sqlite is not installed for mingw; every other header comes from mingw's own directories
    if (cfg.cc.contains("mingw") or cfg.cc.contains("emcc")) and readFile(path).contains("sqlite3.h"): continue
    # what the interpreter cannot do yet (see docs/ARCHITECTURE.md): call C, reinterpret memory
    let src = readFile(path)
    inc checks
    let byTexelc = cfg.cc in ["tinterp", "tjit"] or cfg.cc.startsWith("texelc:")
    let ccName = if cfg.cc.startsWith("texelc:"): cfg.cc[7 .. ^1] else: cfg.cc
    var cmd = quoteShell(if byTexelc: texelc else: texel) & " run " & (if cfg.cc in ["interp", "tinterp"]: "--interp" elif cfg.cc in ["jit", "tjit"]: "--jit" else: "--cc " & ccName)
    for f in cfg.flags & extraFlags: cmd.add " " & quoteShell(f)
    cmd.add " " & quoteShell(path)
    # a program that aborts on purpose leaves its objects alive; that is not a leak
    if expectExit == 101: cmd = "ASAN_OPTIONS=detect_leaks=0 " & cmd
    let r = run(cmd)
    var bad = ""
    let got = r.so.splitLines()
    var gotLines = got
    if gotLines.len > 0 and gotLines[^1] == "": gotLines.setLen(gotLines.len - 1)
    if gotLines != expectOut:
      bad = "stdout differs\n  want: " & $expectOut & "\n  got:  " & $gotLines
    if r.code != expectExit: bad.add "\n  exit status want " & $expectExit & ", got " & $r.code
    for e in expectErr:
      if e notin r.se: bad.add "\n  stderr lacks \"" & e & "\"; it is: " & r.se.strip()
    if r.code == 3 or "internal error" in r.se: bad.add "\n  " & r.se.strip()
    if bad.len > 0:
      inc failures
      echo "FAIL ", shownName, " [", cfg.name, "]: ", bad
removeDir(tmp)
echo (if failures == 0: "all " & $checks & " checks pass" else: $failures & " of " & $checks & " checks failed")
quit(if failures == 0: 0 else: 1)
