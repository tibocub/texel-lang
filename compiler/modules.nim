## Finding, parsing and merging the files of one program.
##
## `import a/b` reads `a/b.texel` next to the importing file; `import std/x` reads texel's own
## library, which is embedded in the compiler. Every module is parsed once, its imports first,
## and all top-level declarations are merged into one flat namespace (qualified `mod.name` and
## privacy are not there yet). Two modules defining the same name is an error; a declaration of
## your own replaces one from `std/prelude`, which every program imports implicitly.
import std/[os, strutils, tables, sets]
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
  of nkFn, nkStruct, nkClass, nkEnum: n.text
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
  for n in tree.kids:
    if n.kind != nkImport: continue
    if n.kids[0].kind == nkName: bad(n.kids[0], "`import ... as` is not supported yet", "modules share one namespace for now")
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
  discard l.active.pop
  l.seen.incl key
  let isPrelude = key == "std:prelude"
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

proc loadProgram*(sm: SourceMap, path: string): Node =
  ## The merged top-level declarations of `path` and everything it imports, prelude first.
  let l = Loader(sm: sm)
  l.visit("std:prelude", "std/prelude.texel", "std/prelude.texel", stdSources["prelude"], "")
  l.visit(absolutePath(path).normalizedPath, extractFilename(path), path, readFile(path), parentDir(path))
  Node(kind: nkBlock, kids: l.decls, lo: 0, hi: 0)
