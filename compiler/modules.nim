## Finding, parsing and merging the files of one program.
##
## `import a/b` reads `a/b.texel` next to the importing file; `import std/x` reads texel's own
## library, which is embedded in the compiler. Every module is parsed once, its imports first,
## and all top-level declarations are merged into one flat namespace, so two modules defining the
## same name is an error; a declaration of your own replaces one from `std/prelude`, which every
## program imports implicitly. On top of that namespace: `import a/b as y` and `y.name` (the
## compiler rewrites `y.name` to `name`, and checks that the module has it), and a top-level
## name starting with `_` is private: any other module that mentions it is an error.
import std/[os, strutils, tables, sets, sequtils]
import ast, diag, parser

const stdSources = {
  "prelude": staticRead("../std/prelude.texel"),
  "math": staticRead("../std/math.texel"),
  "ast": staticRead("../std/ast.texel"),
  "build": staticRead("../std/build.texel"),
  "arena": staticRead("../std/arena.texel"),
}.toTable

proc shift(n: Node, by: int) =
  if by == 0: return
  n.lo += by
  n.hi += by
  for k in n.kids: shift(k, by)

proc bad(n: Node, msg, hint: string) {.noreturn.} = raise newErr(msg, n.lo, n.hi, hint)

proc declName(n: Node): string =
  case n.kind
  of nkFn, nkStruct, nkClass, nkEnum, nkInterface: n.text
  of nkConst: n.kids[0].text
  of nkAnnotated: declName(n.kids[^1])
  else: ""

type Loader = ref object
  sm: SourceMap
  decls: seq[Node]
  owner: Table[string, string]     ## top-level name -> module key that defined it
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
      elif l.owner[nm] != key:
        raise newErr("`" & nm & "` is already defined in module `" & l.shownAs[l.owner[nm]] & "`", n.lo, n.hi,
                     "rename one of them")
    if nm.len > 0: l.owner[nm] = key
    l.decls.add n

proc variableNames(n: Node, objectOfField: bool, into: var HashSet[string]) =
  ## Names this module uses as variables: parameters, and any name that is not just `name.something`.
  if n.kind in {nkImport, nkImportC}: return
  if n.kind == nkParam: into.incl n.text
  if n.kind == nkName and not objectOfField: into.incl n.text
  for k in n.kids: variableNames(k, n.kind == nkField, into)

proc walkNames(l: Loader, key: string, aliases: Table[string, string], privateOwner: Table[string, string], n: Node) =
  if n.kind == nkField and n.kids.len == 1 and n.kids[0].kind == nkName and n.kids[0].text in aliases:
    let target = aliases[n.kids[0].text]
    if n.text notin l.declared[target]:
      raise newErr("module `" & l.shownAs[target] & "` has no `" & n.text & "`", n.lo, n.hi)
    n.kind = nkName
    n.kids = @[]
  if n.kind == nkName and n.text in privateOwner and privateOwner[n.text] != key and n.text notin l.declared[key]:
    raise newErr("`" & n.text & "` is private to module `" & l.shownAs[privateOwner[n.text]] & "`", n.lo, n.hi,
                 "names starting with `_` can only be used in the file that defines them")
  for k in n.kids: walkNames(l, key, aliases, privateOwner, k)

proc resolveNames(l: Loader) =
  ## `alias.name` -> `name`, and the privacy of `_names`, for every module.
  var privateOwner = initTable[string, string]()
  for key, names in l.declared:
    if key == "std:prelude": continue
    for nm in names:
      if nm.startsWith("_"): privateOwner[nm] = key
  for i in 0 ..< l.mods.len:
    let key = l.mods[i].key
    var aliases = l.mods[i].aliases
    var vars: HashSet[string]
    variableNames(l.mods[i].tree, false, vars)
    for a in toSeq(aliases.keys):
      if a in vars: aliases.del a          # a variable of that name: the variable wins, as in any scope
    walkNames(l, key, aliases, privateOwner, l.mods[i].tree)

proc loadProgram*(sm: SourceMap, path: string, text = ""): Node =
  ## The merged top-level declarations of `path` and everything it imports, prelude first.
  ## `text`, when given, is used as the source of `path` instead of reading the file (the REPL).
  let l = Loader(sm: sm)
  l.visit("std:prelude", "std/prelude.texel", "std/prelude.texel", stdSources["prelude"], "")
  l.visit(absolutePath(path).normalizedPath, extractFilename(path), path, (if text.len > 0: text else: readFile(path)), parentDir(path))
  resolveNames(l)
  Node(kind: nkBlock, kids: l.decls, lo: 0, hi: 0)
