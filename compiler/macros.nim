## Macro expansion: before type checking, every call of a macro (and every `comp expr`) is replaced
## by what the macro returns.
##
## A macro is ordinary texel code over the `Ast` class of `std/ast`. To expand one round of
## invocations the compiler writes a small texel program (the "driver"): the macros as functions,
## and a `main` that builds each invocation's arguments as `Ast` values, calls the macro and
## prints the resulting tree. That program is compiled and run (by `run`, which texel.nim
## supplies), and the printed trees are read back and spliced in. Output a macro prints
## itself (`print(...)`) goes to the compiler's output. Invocations are expanded outermost
## first, and what a macro returns is scanned again, so macros may expand to macro calls.
##
## Hygiene: a local variable that the quoted code itself introduces (`let`, `var`, a `for` or lambda
## variable, a `match` arm binding, a parameter) gets a name that is unique to this one expansion
## (`tmp` becomes `tmp__h0_3`), in every place the quote uses it. Code the caller passes in with `$x`
## is never renamed, so the two cannot capture each other. To introduce a name the caller's code
## can see on purpose, build it with `ident("it")` and splice it in with `$`.
## Names the quote only *uses* (functions, types, the caller's variables) are left alone: they are
## looked up where the expansion lands, as before.
##
## Not done yet: macros calling functions of the program being compiled, and macros defined in one
## module for another (the macro must be in the program; imports work).
import std/[strutils, tables, sets]
import ast, diag, printer

type
  Runner* = proc (driver: string, what: string): string

  Site = object
    parent: Node
    index: int
    node: Node

proc bad(n: Node, msg: string, hint = "") {.noreturn.} = raise newErr(msg, n.lo, n.hi, hint)

proc str(s: string): Node = newNode(nkStr, 0, 0, s)
proc num(i: int): Node = newNode(nkInt, 0, 0, $i)
proc name(s: string): Node = newNode(nkName, 0, 0, s)
proc call(f: string, args: seq[Node]): Node = newNode(nkCall, 0, 0, "", @[name(f)] & args)

proc nodeCall(n: Node, sm: SourceMap): Node =
  ## texel code that builds `n` as an Ast value
  var kids: seq[Node]
  for k in n.kids: kids.add nodeCall(k, sm)
  let f = sm.files[sm.fileAt(n.lo)]
  let src = (if n.hi > n.lo and n.lo >= f.base and n.hi - f.base <= f.src.len: f.src[n.lo - f.base ..< n.hi - f.base] else: "")
  call("node", @[str(kindName(n.kind)), num(n.lo), num(n.hi), num(if nfWide in n.flags: 1 else: 0),
                 str(n.text), str(n.tparams.join(",")), str(src), newNode(nkArray, 0, 0, "", kids)])

proc patternNames(p: Node, into: var HashSet[string]) =
  ## The names a pattern binds: `x`, `a, b`, or the arguments of `ok(v)`.
  case p.kind
  of nkName: into.incl p.text
  of nkTuple: (for k in p.kids: patternNames(k, into))
  of nkCall: (for k in p.kids[1 .. ^1]: patternNames(k, into))   # the callee is a variant, not a binding
  else: discard

proc binders(q: Node, into: var HashSet[string]) =
  ## The local names the quoted code introduces itself (not through `$`).
  case q.kind
  of nkUnquote: return
  of nkLet, nkVar: patternNames(q.kids[0], into)
  of nkFor: patternNames(q.kids[0], into)
  of nkArm:                                   # `ok(v)` binds v; a bare name (`none`) is a variant
    if q.kids[0].kind == nkCall: patternNames(q.kids[0], into)
  of nkParam: into.incl q.text
  else: discard
  for k in q.kids: binders(k, into)

proc buildQuote(q: Node, hyg: HashSet[string]): Node =
  ## texel code that builds the quoted syntax; `$x` becomes `lift(x)`
  if q.kind == nkUnquote: return call("lift", @[q.kids[0]])
  # a block holding only `$x` is x itself, as a block (so `$body` does not nest a scope in a scope)
  if q.kind == nkBlock and q.kids.len == 1 and q.kids[0].kind == nkUnquote:
    return call("as_block", @[call("lift", @[q.kids[0].kids[0]])])
  var kids: seq[Node]
  for k in q.kids:
    if q.kind == nkBlock and k.kind == nkUnquote:      # `$x` as a statement: x's statements join this block
      kids.add call("splice", @[call("lift", @[k.kids[0]])])
    else: kids.add buildQuote(k, hyg)
  var arr = newNode(nkArray, 0, 0, "", kids)
  if q.kind == nkBlock: arr = call("flat", @[arr])
  var text = str(q.text)
  if q.kind in {nkName, nkParam} and q.text in hyg:
    text = newNode(nkBinary, 0, 0, "+", @[text, name("hyg_sfx")])
  call("node", @[str(kindName(q.kind)), num(0), num(0), num(if nfWide in q.flags: 1 else: 0),
                 text, str(q.tparams.join(",")), str(""), arr])

proc expandQuotes(n: Node) =
  for i in 0 ..< n.kids.len:
    let k = n.kids[i]
    if k.kind == nkQuote:
      var body = k.kids[0]
      if body.kind == nkBlock and body.kids.len == 1: body = body.kids[0]
      var hyg: HashSet[string]
      binders(body, hyg)
      hyg.excl "_"
      hyg.excl "self"
      n.kids[i] = buildQuote(body, hyg)
    else:
      expandQuotes(k)

type Reader = object
  s: string
  pos: int

proc word(r: var Reader): string =
  let start = r.pos
  while r.pos < r.s.len and r.s[r.pos] notin {' ', '\n'}: inc r.pos
  result = r.s[start ..< r.pos]
  if r.pos < r.s.len and r.s[r.pos] == ' ': inc r.pos     # a newline ends the tree; the caller skips it

proc sized(r: var Reader): string =
  ## `len:bytes `
  let start = r.pos
  while r.s[r.pos] != ':': inc r.pos
  let n = parseInt(r.s[start ..< r.pos])
  inc r.pos
  result = r.s[r.pos ..< r.pos + n]
  r.pos += n + 1

proc readNode(r: var Reader, at: Node): Node =
  let kind = parseEnum[NodeKind]("nk" & r.word())
  let lo = parseInt(r.word())
  let hi = parseInt(r.word())
  let flags = parseInt(r.word())
  let text = r.sized()
  let extra = r.sized()
  let count = parseInt(r.word())
  result = newNode(kind, lo, hi, text)
  if hi == 0:                       # made by the macro: point at the invocation
    result.lo = at.lo
    result.hi = at.hi
  if (flags and 1) != 0: result.flags.incl nfWide
  if extra.len > 0: result.tparams = extra.split(',')
  for i in 0 ..< count: result.kids.add readNode(r, at)

proc findSites(n: Node, macros: Table[string, Node], sites: var seq[Site]) =
  for i in 0 ..< n.kids.len:
    let k = n.kids[i]
    if k.kind == nkComp or (k.kind == nkCall and k.kids[0].kind == nkName and k.kids[0].text in macros):
      sites.add Site(parent: n, index: i, node: k)
    else:
      findSites(k, macros, sites)

proc hasComp(n: Node): bool =
  if n.kind == nkComp: return true
  for k in n.kids:
    if hasComp(k): return true

proc expandMacros*(sm: SourceMap, tree: Node, run: Runner): Node =
  var macros: Table[string, Node]
  var rest: seq[Node]
  for d in tree.kids:
    if d.kind == nkMacro:
      if d.text in macros: bad(d, "the macro `" & d.text & "` is defined twice")
      macros[d.text] = d
    else: rest.add d
  let root = Node(kind: tree.kind, kids: rest, lo: tree.lo, hi: tree.hi)
  if macros.len == 0 and not hasComp(root): return root
  for round in 0 ..< 32:
    var sites: seq[Site]
    findSites(root, macros, sites)
    if sites.len == 0: return root
    # the driver program
    var fns: seq[Node]
    var used: seq[string]
    var stmts: seq[Node]
    for i, s in sites:
      var call: Node
      if s.node.kind == nkComp:
        let fname = "comp_" & $i
        fns.add newNode(nkFn, 0, 0, fname, @[newNode(nkParams, 0, 0), name("Ast"),
                        newNode(nkBlock, 0, 0, "", @[call("lift", @[s.node.kids[0]])])])
        call = Node(kind: nkCall, kids: @[name(fname)])
      else:
        let m = macros[s.node.kids[0].text]
        let args = s.node.kids[1 .. ^1]
        if args.len != m.kids[0].kids.len:
          bad(s.node, "the macro `" & m.text & "` takes " & $m.kids[0].kids.len & " argument(s), found " & $args.len)
        if m.text notin used:
          used.add m.text
          var params = newNode(nkParams, 0, 0)
          params.kids.add newNode(nkParam, 0, 0, "hyg_sfx", @[name("str"), newNode(nkEmpty, 0, 0)])
          for p in m.kids[0].kids:
            params.kids.add newNode(nkParam, 0, 0, p.text, @[name("Ast"), newNode(nkEmpty, 0, 0)])
          let body = Node(kind: nkBlock, kids: m.kids[1].kids)
          expandQuotes(body)
          fns.add newNode(nkFn, 0, 0, "macro_" & m.text, @[params, name("Ast"), body])
        var cargs: seq[Node]
        for a in args: cargs.add nodeCall(a, sm)
        call = Node(kind: nkCall, kids: @[name("macro_" & m.text), str("__h" & $round & "_" & $i)] & cargs)
      stmts.add Node(kind: nkCall, kids: @[name("print"), newNode(nkBinary, 0, 0, "+",
                     @[str("@@R" & $i & " "), Node(kind: nkCall, kids: @[name("ast_write"), call])])])
    let main = newNode(nkFn, 0, 0, "main", @[newNode(nkParams, 0, 0), newNode(nkEmpty, 0, 0), newNode(nkBlock, 0, 0, "", stmts)])
    let driver = "import std/ast\n" & printNode(newNode(nkBlock, 0, 0, "", fns & main))
    let output = run(driver, (if used.len > 0: "macro " & used.join(", ") else: "comp"))
    # read the results back; everything else the macros printed goes to the compiler's output
    var r = Reader(s: output)
    var done = 0
    var shown = ""
    while r.pos < output.len:
      let marker = output.find("@@R", r.pos)
      if marker < 0:
        shown.add output[r.pos .. ^1]
        break
      shown.add output[r.pos ..< marker]
      r.pos = marker + 3
      let idx = parseInt(r.word())
      let site = sites[idx]
      let res = readNode(r, site.node)
      if r.pos < output.len and output[r.pos] == '\n': inc r.pos
      site.parent.kids[site.index] = res
      inc done
    stderr.write shown
    if done != sites.len: bad(sites[0].node, "a macro did not produce a result")
  bad(root, "macro expansion does not stop (more than 32 rounds)")
