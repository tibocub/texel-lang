## The texel syntax tree. One uniform node shape on purpose: macros receive and
## build this data, so it has to be small and regular.
##
##   Node = kind + text + kids + span (+ a few flags)
##
## `text` holds a name, an operator, or a literal's value; `kids` holds the
## sub-nodes in the fixed order documented per kind below. Optional children are
## always present and are `nkEmpty` when absent, so positions never shift.
import std/strutils

type
  NodeKind* = enum
    # --- leaves (text = value) ---
    nkEmpty        ## absent optional child
    nkName         ## identifier, text = name (`_` is the pipe placeholder)
    nkInt          ## text = source text, suffix included ("0x1F", "5ull")
    nkFloat        ## text = source text ("1.5", "2e3", "1.5f")
    nkStr          ## text = decoded content (no interpolation)
    nkCStr         ## c"..." : text = decoded content
    nkChar         ## 'a' or U'a' (flag nfWide) : text = decoded character
    nkBool         ## text = "true" | "false"
    nkNull         ## NULL
    # --- strings with holes ---
    nkInterp       ## kids = nkStr | nkFmt, alternating as written
    nkFmt          ## text = format spec ("" if none); kids = [expr]
    # --- expressions ---
    nkBinary       ## text = op; kids = [lhs, rhs]   (also |>, ??, ?:)
    nkUnary        ## text = op (! ~ - + * &); kids = [operand]
    nkAssign       ## text = op (= += ...); kids = [target, value]
    nkTernary      ## kids = [cond, then, else]
    nkCast         ## kids = [expr, type]
    nkIs           ## `x is T`: kids = [expr, type]
    nkRange        ## text = ".." | "..="; kids = [lo, hi]
    nkPropagate    ## postfix `?`; kids = [expr]
    nkCall         ## kids = [callee, arg...]; a trailing nkBlock is a block argument
    nkNamedArg     ## text = name; kids = [value]
    nkIndex        ## kids = [obj, index]
    nkField        ## text = field; kids = [obj]
    nkArrow        ## text = field; kids = [ptr]   (p->x)
    nkArray        ## kids = items
    nkMap          ## kids = nkPair...
    nkPair         ## kids = [key, value]
    nkTuple        ## kids = items; zero kids is the unit value `()`
    nkLambda       ## kids = [params, body]   (body: expr or nkBlock)
    nkQuote        ## kids = [body]   (code as data)
    nkUnquote      ## kids = [expr]   ($x, $(expr)) inside a quote
    # --- types ---
    nkTyPtr        ## T*  ; kids = [T]
    nkTyNullable   ## T?  ; kids = [T]
    nkTyFn         ## fn(A, B): R ; kids = [A, B, ..., R|empty]  (a function-pointer type)
    nkTyGeneric    ## Name[A, B] ; kids = [base, arg...]
    # --- statements and declarations ---
    nkBlock        ## kids = statements; value is the last one
    nkLet          ## kids = [name, type|empty, init|empty]
    nkVar          ## same shape as nkLet
    nkConst        ## same shape as nkLet
    nkIf           ## kids = [cond, then, else|empty]  (else-if nests an nkIf)
    nkWhile        ## kids = [cond, body]
    nkFor          ## kids = [pattern, iter, body]  (pattern: nkName | nkTuple)
    nkMatch        ## kids = [scrutinee, arm...]
    nkArm          ## kids = [pattern, guard|empty, body]   (patterns are expressions)
    nkReturn       ## kids = [value|empty]
    nkBreak
    nkContinue
    nkDefer        ## kids = [expr]
    nkUnsafe       ## kids = [body]
    nkComp         ## kids = [expr]   evaluated at compile time
    nkFn           ## text = name; kids = [params, ret type|empty, body|empty]
    nkParams       ## kids = nkParam...
    nkParam        ## text = name; kids = [type|empty, default|empty]
    nkStruct       ## text = name; kids = [super|empty, member...]
    nkClass        ## same shape as nkStruct; kids[0] is empty, a name, or an nkTuple of names (a base class
                   ## and/or interfaces, as written after `<`)
    nkInterface    ## text = name; kids = [empty, nkFn...]: methods with no body
    nkEnum         ## text = name; kids = [nkVariant...]
    nkVariant      ## text = name; kids = [nkParams|empty]   (payload fields as `name: Type`)
    nkFieldDecl    ## text = name; kids = [type, default|empty]
    nkMacro        ## text = name; kids = [params, body]
    nkAnnotated    ## kids = [nkAttr..., declaration]
    nkAttr         ## text = name; kids = args
    nkImport       ## text = module path ("std/math"); kids = [alias|empty]
    nkImportC      ## text = header name; kids = [alias|empty]

  NodeFlag* = enum
    nfGrouped      ## written inside parentheses (matters for the operator-mix check)
    nfWide         ## char literal written U'x'
    nfVar          ## parameter written `var name` (a mutable reference, used for `var self`)
    nfRef          ## parameter written `ref name`: a read-only reference, no copy
    nfFlags        ## nkEnum written `flags Name`: a set of bit flags (the checker turns it into a struct and operators)

  Node* = ref object
    kind*: NodeKind
    text*: string
    kids*: seq[Node]
    lo*, hi*: int          ## source span, byte offsets
    flags*: set[NodeFlag]
    tparams*: seq[string]  ## nkFn, nkStruct, nkClass, nkEnum: type parameters `[T, E]`

proc newNode*(kind: NodeKind, lo, hi: int, text = "", kids: seq[Node] = @[]): Node =
  Node(kind: kind, text: text, kids: kids, lo: lo, hi: hi)

proc empty*(at: int): Node = newNode(nkEmpty, at, at)

proc escapeStr*(s: string, quote = '"'): string =
  ## Escape a decoded string for source text. `#{` is escaped so it stays literal.
  for i, c in s:
    case c
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    of '\0': result.add "\\0"
    of '\\': result.add "\\\\"
    of '#':
      if i + 1 < s.len and s[i + 1] == '{': result.add "\\#" else: result.add '#'
    of '"', '\'':
      if c == quote: result.add '\\'
      result.add c
    elif ord(c) < 32 or ord(c) == 127: result.add "\\x" & toHex(ord(c), 2)
    else: result.add c

proc kindName*(k: NodeKind): string = ($k)[2 .. ^1]

proc dump*(n: Node): string =
  ## Canonical one-line form, e.g. Binary(+, Int(1), Binary(*, Int(2), Name(x))).
  ## Ignores spans and flags: two trees are "the same program" iff their dumps match.
  if n.kind == nkEmpty: return "Empty"
  var parts: seq[string]
  case n.kind
  of nkStr, nkCStr, nkChar: parts.add "\"" & escapeStr(n.text) & "\""
  else:
    if n.text.len > 0: parts.add n.text
  if n.tparams.len > 0: parts.add "<" & n.tparams.join(",") & ">"
  for k in n.kids: parts.add dump(k)
  result = kindName(n.kind)
  if nfWide in n.flags: result.add "U"
  if parts.len > 0: result.add "(" & parts.join(", ") & ")"
