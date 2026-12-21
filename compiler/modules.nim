## Finding, parsing and merging the files of one program.
##
## `import a/b` reads `a/b.texel` next to the importing file; `import std/x` reads texel's own
## library, which is embedded in the compiler. Every module is parsed once, its imports first,
## and all top-level declarations are merged into one tree. A name that only one module defines
## stays as written. When two modules define the same name, each definition is renamed
## `module__name` (and every use inside that module follows); another module then picks one with
## `import a/b as y` and `y.name`, or, when it imports only one of them, by writing the plain name;
## when both are imported, the plain name is an error that says to qualify it. A declaration of your
## own replaces one from `std/prelude`, which every program imports implicitly. `y.name` is
## rewritten to the (possibly renamed) name, after checking that the module has it, and a top-level
## name starting with `_` is private: any other module that mentions it is an error.
import std/[os, strutils, tables, sets, sequtils]
import ast, diag, parser

const stdSources = {
  "prelude": staticRead("../std/prelude.texel"),
  "math": staticRead("../std/math.texel"),
  "ast": staticRead("../std/ast.texel"),
  "build": staticRead("../std/build.texel"),
  "arena": staticRead("../std/arena.texel"),
  "str": staticRead("../std/str.texel"),
  "os": staticRead("../std/os.texel"),
  "fmt": staticRead("../std/fmt.texel"),
}.toTable

# ------------------------------------------------------------------ tags

var activeTags*: HashSet[string]   ## set by the driver before loading: what `@linux`, `@!windows`, `@any(a, b)` test

const builtinTags = ["linux", "windows", "macos", "bsd", "freebsd", "openbsd", "netbsd", "android", "ios", "wasm", "posix",
                     "x86_64", "x86", "aarch64", "arm", "riscv64", "bits32", "bits64", "interp", "compiled"]
const realAttrs = ["export", "cabi", "nogc"]    ## attributes that are not tags

proc hostTags*(cc: string, interp: bool): seq[string] =
  ## The built-in tags that hold for this build: operating system, CPU, word size, and which backend runs it.
  var os: string
  var arch = ""
  if "mingw" in cc or cc.endsWith(".exe"): (os = "windows"; arch = "x86_64")
  elif "emcc" in cc: (os = "wasm"; arch = "wasm")
  elif "android" in cc: os = "android"
  else:
    os = case hostOS
         of "linux": "linux"
         of "macosx": "macos"
         of "windows": "windows"
         of "freebsd": "freebsd"
         of "openbsd": "openbsd"
         of "netbsd": "netbsd"
         else: hostOS
  result.add os
  if os in ["freebsd", "openbsd", "netbsd"]: result.add "bsd"
  if os notin ["windows", "wasm"]: result.add "posix"
  if arch == "": arch = (case hostCPU
                          of "amd64": "x86_64"
                          of "arm64": "aarch64"
                          of "i386": "x86"
                          else: hostCPU)
  result.add arch
  result.add (if arch in ["x86", "arm", "wasm32"]: "bits32" else: "bits64")
  result.add (if interp: "interp" else: "compiled")

proc editDistance(a, b: string): int =
  var prev = toSeq(0 .. b.len)
  for i in 1 .. a.len:
    var cur = @[i]
    for j in 1 .. b.len:
      cur.add min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + (if a[i - 1] == b[j - 1]: 0 else: 1))
    prev = cur
  prev[b.len]

proc tagHolds(n: Node): bool =
  ## Does the tag test `n` (an attribute `@x`, `@!x`, `@any(..)`, `@all(..)`, or an argument of those) hold?
  proc nameHolds(name: string, at: Node): bool =
    if name notin activeTags:
      for b in builtinTags:        # a typo of a built-in tag would silently disable the code: refuse it
        if name != b and name.len > 2 and editDistance(name, b) <= 1:
          raise newErr("unknown tag `" & name & "`", at.lo, at.hi,
                       "did you mean `" & b & "`? (a tag of your own is switched on with --tag " & name & ")")
    name in activeTags
  proc test(a: Node): bool =
    case a.kind
    of nkName: nameHolds(a.text, a)
    of nkUnary:
      if a.text != "!": raise newErr("only `!` can be used inside a tag test", a.lo, a.hi)
      not test(a.kids[0])
    else: raise newErr("a tag test names tags, like `linux` or `!windows`", a.lo, a.hi)
  case n.text
  of "any": n.kids.anyIt(test(it))
  of "all": n.kids.allIt(test(it))
  else:
    if n.kids.len > 0: raise newErr("tag `@" & n.text & "` takes no arguments", n.lo, n.hi, "use `@any(a, b)` or `@all(a, b)` to combine tags")
    if n.text.startsWith("!"): not nameHolds(n.text[1 .. ^1], n) else: nameHolds(n.text, n)

proc filterTags(n: Node) =
  ## Remove every declaration or statement whose tags do not hold, and the tag attributes of the rest.
  var keep: seq[Node]
  for k in n.kids:
    if k.kind == nkAnnotated:
      var holds = true
      var real: seq[Node]
      for a in k.kids[0 ..< ^1]:
        if a.text in realAttrs: real.add a
        elif not tagHolds(a): holds = false
      if not holds: continue
      if real.len == 0: keep.add k.kids[^1]
      else:
        k.kids = real & @[k.kids[^1]]
        keep.add k
    else: keep.add k
  n.kids = keep
  for k in n.kids: filterTags(k)

proc shift(n: Node, by: int) =
  if by == 0: return
  n.lo += by
  n.hi += by
  for k in n.kids: shift(k, by)

proc bad(n: Node, msg, hint: string) {.noreturn.} = raise newErr(msg, n.lo, n.hi, hint)

proc declName(n: Node): string =
  case n.kind
  of nkFn, nkStruct, nkClass, nkEnum, nkInterface: n.text
  of nkConst, nkVar: n.kids[0].text
  of nkAnnotated: declName(n.kids[^1])
  else: ""

type Loader = ref object
  sm: SourceMap
  decls: seq[Node]
  owner: Table[string, string]     ## top-level name -> module key that defined it
  dups: Table[string, seq[string]] ## top-level name -> every module key that defines it (more than one: renamed)
  shownAs: Table[string, string]   ## module key -> name for messages
  seen: HashSet[string]            ## modules already loaded
  active: seq[string]              ## modules being loaded, to catch import cycles
  cImports: HashSet[string]        ## `header as alias`, so two modules may import the same header
  mods: seq[tuple[key: string, tree: Node, aliases: Table[string, string]]]  ## per module: import alias -> module key
  declared: Table[string, HashSet[string]]   ## module key -> its top-level names

proc visit(l: Loader, key, name, shown, src, dir: string) =
  if key in l.seen: return
  let base = l.sm.add(name, shown, src)
  var tree: Node
  try: tree = parseModule(src)
  except TexelError as e:
    e.lo += base
    e.hi += base
    raise
  shift(tree, base)
  try: filterTags(tree)
  except TexelError as e:
    raise
  l.active.add key
  l.shownAs[key] = name
  var aliases = initTable[string, string]()
  var cAliases: HashSet[string]
  for n in tree.kids:
    if n.kind == nkImportC: cAliases.incl (if n.kids[0].kind == nkName: n.kids[0].text else: n.text.splitFile.name)
  for n in tree.kids:
    if n.kind != nkImport: continue
    var k2, name2, shown2, src2, dir2: string
    if n.text.startsWith("std/"):
      let m = n.text[4 .. ^1]
      if m notin stdSources:
        var all: seq[string]
        for k in stdSources.keys: all.add "std/" & k
        raise newErr("there is no module `" & n.text & "`", n.lo, n.hi, "available: " & all.join(", "))
      k2 = "std:" & m
      name2 = "std/" & m & ".texel"
      shown2 = name2
      src2 = stdSources[m]
      dir2 = ""
    else:
      let path = dir / (n.text & ".texel")
      if not fileExists(path):
        raise newErr("cannot find module `" & n.text & "`", n.lo, n.hi, "looked for " & path)
      k2 = absolutePath(path).normalizedPath
      name2 = n.text & ".texel"
      shown2 = path
      src2 = readFile(path)
      dir2 = parentDir(path)
    if k2 in l.active: raise newErr("modules import each other in a circle (through `" & n.text & "`)", n.lo, n.hi)
    visit(l, k2, name2, shown2, src2, dir2)
    let alias = if n.kids[0].kind == nkName: n.kids[0].text else: n.text.split('/')[^1]
    if alias in aliases and aliases[alias] != k2: bad(n, "`" & alias & "` names two different modules here", "use `import ... as other`")
    if alias in cAliases: bad(n, "`" & alias & "` is also the name of a C import in this file", "use `import ... as other`")
    aliases[alias] = k2
  discard l.active.pop
  l.seen.incl key
  let isPrelude = key == "std:prelude"
  var mine: HashSet[string]
  for n in tree.kids:
    let dn = declName(n)
    if dn.len > 0: mine.incl dn
  l.declared[key] = mine
  l.mods.add (key, tree, aliases)
  for n in tree.kids:
    if n.kind == nkImport: continue
    if n.kind == nkImportC:
      let id = n.text & " as " & (if n.kids[0].kind == nkName: n.kids[0].text else: "")
      if id in l.cImports: continue
      l.cImports.incl id
    let nm = declName(n)
    if nm.len > 0 and nm in l.owner:
      if l.owner[nm] == "std:prelude" and not isPrelude:
        var keep: seq[Node]                       # your declaration replaces the prelude's
        for d in l.decls:
          if declName(d) != nm: keep.add d
        l.decls = keep
    if nm.len > 0:
      if nm notin l.dups: l.dups[nm] = @[]
      if key notin l.dups[nm]: l.dups[nm].add key
      l.owner[nm] = key
    l.decls.add n

proc variableNames(n: Node, objectOfField: bool, into: var HashSet[string]) =
  ## Names this module uses as variables: parameters, and any name that is not just `name.something`.
  if n.kind in {nkImport, nkImportC}: return
  if n.kind == nkParam: into.incl n.text
  if n.kind == nkName and not objectOfField: into.incl n.text
  for k in n.kids: variableNames(k, n.kind == nkField, into)

proc stemOf(l: Loader, key: string): string =
  ## The module's name as part of a renamed declaration: `lexer` for `lexer.texel`.
  for ch in l.shownAs[key].splitFile.name:
    result.add (if ch.isAlphaNumeric or ch == '_': ch else: '_')

proc renameIn(n: Node, from0, to: string) =
  if n.kind == nkName and n.text == from0: n.text = to
  for k in n.kids: renameIn(k, from0, to)

proc walkNames(l: Loader, key: string, aliases: Table[string, string], privateOwner: Table[string, string],
               clash: Table[string, Table[string, string]], n: Node) =
  if n.kind == nkField and n.kids.len == 1 and n.kids[0].kind == nkName and n.kids[0].text in aliases:
    let target = aliases[n.kids[0].text]
    if n.text notin l.declared[target]:
      raise newErr("module `" & l.shownAs[target] & "` has no `" & n.text & "`", n.lo, n.hi)
    n.kind = nkName
    n.kids = @[]
    if n.text in clash and target in clash[n.text]: n.text = clash[n.text][target]
  elif n.kind == nkName and n.text in clash and n.text notin l.declared[key]:
    # a plain name that several modules define: the one module among this one's imports that has it
    var from0: seq[string]
    for a, target in aliases:
      if target in clash[n.text] and target notin from0: from0.add target
    if from0.len == 1: n.text = clash[n.text][from0[0]]
    elif from0.len > 1:
      var shown: seq[string]
      for t in from0: shown.add "`" & l.shownAs[t].splitFile.name & "." & n.text & "`"
      raise newErr("`" & n.text & "` is defined in " & $from0.len & " of the modules imported here", n.lo, n.hi, "write " & shown.join(" or "))
  if n.kind == nkName and n.text in privateOwner and privateOwner[n.text] != key and n.text notin l.declared[key]:
    raise newErr("`" & n.text & "` is private to module `" & l.shownAs[privateOwner[n.text]] & "`", n.lo, n.hi,
                 "names starting with `_` can only be used in the file that defines them")
  for k in n.kids: walkNames(l, key, aliases, privateOwner, clash, k)

proc resolveNames(l: Loader) =
  ## Renames the names several modules define, `alias.name` -> `name`, and the privacy of `_names`, for every module.
  var clash: Table[string, Table[string, string]]       ## name -> module key -> its new name
  for nm, keys in l.dups:
    var real: seq[string]
    for k in keys:
      if k != "std:prelude": real.add k
    if real.len < 2: continue
    clash[nm] = initTable[string, string]()
    for k in real: clash[nm][k] = l.stemOf(k) & "__" & nm
  # the definitions, and every mention inside the module that defines them
  for i in 0 ..< l.mods.len:
    let key = l.mods[i].key
    for nm, byMod in clash:
      if key in byMod:
        for d in l.mods[i].tree.kids:
          var dd = d
          if dd.kind == nkAnnotated: dd = dd.kids[^1]
          if declName(dd) != nm: continue
          if dd.kind in {nkConst, nkVar}: dd.kids[0].text = byMod[key] else: dd.text = byMod[key]
        renameIn(l.mods[i].tree, nm, byMod[key])
  var privateOwner = initTable[string, string]()
  for key, names in l.declared:
    if key == "std:prelude": continue
    for nm in names:
      if nm.startsWith("_") and nm notin clash: privateOwner[nm] = key
  for i in 0 ..< l.mods.len:
    let key = l.mods[i].key
    var aliases = l.mods[i].aliases
    var vars: HashSet[string]
    variableNames(l.mods[i].tree, false, vars)
    for a in toSeq(aliases.keys):
      if a in vars: aliases.del a          # a variable of that name: the variable wins, as in any scope
    walkNames(l, key, aliases, privateOwner, clash, l.mods[i].tree)

proc loadProgram*(sm: SourceMap, path: string, text = ""): Node =
  ## The merged top-level declarations of `path` and everything it imports, prelude first.
  ## `text`, when given, is used as the source of `path` instead of reading the file (the REPL).
  let l = Loader(sm: sm)
  l.visit("std:prelude", "std/prelude.texel", "std/prelude.texel", stdSources["prelude"], "")
  l.visit(absolutePath(path).normalizedPath, extractFilename(path), path, (if text.len > 0: text else: readFile(path)), parentDir(path))
  resolveNames(l)
  Node(kind: nkBlock, kids: l.decls, lo: 0, hi: 0)
