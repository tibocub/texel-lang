## `@nogc`: a function marked so must not create, copy or drop a counted reference, nor call
## anything that does. This is a check over the typed IR, so it sees exactly what the backend will run.
## A function that is not marked is inferred the same way, so a @nogc function may call helpers
## without those being marked.
import std/[tables, sets, strutils]
import ir, diag

type Why = tuple[loc: Loc, msg: string]

proc ownerOf(name, vname: string): string = name[0 ..< name.len - vname.len - 2]

proc checkNoGc*(prog: IProgram, marked, markedGeneric: HashSet[string]) =
  ## Raises TexelError at the first marked function that is not free of counted-reference traffic.
  var why = initTable[string, Why]()
  var calls = initTable[string, seq[tuple[callee: string, loc: Loc]]]()
  var names: HashSet[string]
  for f in prog.funcs: names.incl f.name
  proc implOf(k: Ty, m: string): string =
    var cur = plainClass(k)
    while not cur.isNil:
      if (cur.sname & "__" & m) in names: return cur.sname & "__" & m
      cur = cur.super
    ""
  for f in prog.funcs:
    var first: Why
    var found = false
    var cs: seq[tuple[callee: string, loc: Loc]]
    proc flag(loc: Loc, msg: string) =
      if not found:
        found = true
        first = (loc, msg)
    proc walk(e: IExpr) =
      if e.isNil: return
      case e.kind
      of ieRetain: flag(e.loc, "copies a counted reference here")
      of ieNew: flag(e.loc, "creates a class object here")
      of ieClosure: flag(e.loc, "creates a closure here")
      of ieCallClosure: flag(e.loc, "calls a closure here, and nothing says what it does")
      of ieArrayLit: flag(e.loc, "creates an array here")
      of ieInterp: flag(e.loc, "builds a string here")
      of ieBuiltin:
        case e.builtin
        of bStrCat: flag(e.loc, "joins strings here")
        of bArrPush: flag(e.loc, "grows an array here")
        of bArrPop: flag(e.loc, "takes a counted element out of an array here")
        of bWeakNew, bWeakGet: flag(e.loc, "uses a weak reference here")
        else: discard
      of ieCall:
        if e.vcls.len > 0:
          for k in prog.structs:
            if k.kind == tyClass and isSubclass(k, Ty(kind: tyClass, sname: e.vcls)):
              let impl = implOf(k, e.vname)
              if impl.len > 0: cs.add (impl, e.loc)
        else: cs.add (e.sval, e.loc)
      else: discard
      for a in e.args: walk(a)
    proc stmts(ss: seq[IStmt]) =
      for s in ss:
        # a release without a source span closes a scope; whatever created the value is flagged on its own
        if s.kind == isRelease and needsRc(s.a.ty) and not (s.loc.lo == 0 and s.loc.hi == 0):
          flag(s.loc, "drops a counted reference here")
        walk(s.a)
        walk(s.b)
        stmts(s.body)
        stmts(s.els)
    stmts(f.body)
    if found: why[f.name] = first
    calls[f.name] = cs
  var changed = true
  while changed:                    # a function that calls a counting one counts too
    changed = false
    for f in prog.funcs:
      if f.name in why: continue
      for (callee, loc) in calls[f.name]:
        if callee in why:
          why[f.name] = (loc, "calls `" & callee & "`, which " & why[callee].msg.replace("here", "inside it"))
          changed = true
          break
  for f in prog.funcs:
    var isMarked = f.name in marked
    for g in markedGeneric:
      if f.name.startsWith(g & "__"): isMarked = true
    if isMarked and f.name in why:
      let w = why[f.name]
      let (lo, hi) = if w.loc.lo == 0 and w.loc.hi == 0: (f.loc.lo, f.loc.hi) else: (w.loc.lo, w.loc.hi)
      raise newErr("`" & f.name & "` is @nogc but " & w.msg, lo, hi,
                   "a @nogc function may read the counted objects it is given, but not copy, create or drop them; " &
                   "use raw pointers or `own` values for what it keeps")
