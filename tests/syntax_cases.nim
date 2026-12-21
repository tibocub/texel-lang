## Small programs that must parse (expect "") or fail with a message containing
## the given text. Valid cases also have to survive print + parse unchanged.
import std/strutils
import ../compiler/[ast, diag, parser, printer]

const cases: seq[(string, string)] = @[
  # tuples, default arguments, top-level variables, nested functions
  ("fn f(): (int, str)\n  (1, \"a\")\n", ""),
  ("fn g(a: int, b: int = 5): int = a + b\n", ""),
  ("let (a, b) = f()\nx = t.0 + t.1\n", ""),
  ("var counter = 0\nvar names: array[str] = []\n", ""),
  ("fn outer()\n  fn inner(x: int): int = x\n  inner(1)\n", ""),
  ("fn f()\n  for o in [\"a\", \"b\",\n            \"c\"]\n    g(o)\n", ""),
  ("fn f(): (int)\n  1\n", "at least two members"),
  ("let (a) = f()\n", "at least two names"),
  # enums and type parameters
  ("enum Color\n  Red\n  Green\n", ""),
  ("enum Shape\n  Circle(r: double)\n  Rect(w: double, h: double)\n  Empty\n", ""),
  ("enum Result[T, E]\n  ok(value: T)\n  err(error: E)\n", ""),
  ("struct Box[T]\n  v: T\n", ""),
  ("fn first[T](a: array[T]): T\n  a[0]\n", ""),
  ("enum Empty\n", "needs its variants"),
  # operator-mix rule: C's precedence, but ambiguous mixes need parentheses
  ("x = a & 1 == 0\n", "needs parentheses"),
  ("x = (a & 1) == 0\n", ""),
  ("x = a & (1 == 0)\n", ""),
  ("x = 1 << 2 + 3\n", "needs parentheses"),
  ("x = 1 << (2 + 3)\n", ""),
  ("x = a && b || c\n", "needs parentheses"),
  ("x = a && b && c\n", ""),
  ("x = a || b && c\n", "needs parentheses"),
  ("x = a < b < c\n", "needs parentheses"),
  ("x = a == b && c != d\n", ""),
  ("x = a + b * c - d\n", ""),
  ("x = a & b | c\n", "needs parentheses"),
  ("x = a << 2 | b\n", ""),
  ("x = a ?? b || c\n", "needs parentheses"),
  # `?`: postfix touches its operand, ternary has spaces
  ("x = f()? + 1\n", ""),
  ("x = c ? -1 : 2\n", ""),
  ("x = c ? a : d ? b : e\n", ""),
  ("x = c?a:b\n", "unexpected"),
  ("x = a ?: b\n", ""),
  ("x = a ?? b ?? c\n", ""),
  # casts and pointers
  ("x = *(a as int32_t*)\n", ""),
  ("x = a as double * 2\n", ""),
  ("let p: Node? = NULL\n", ""),
  ("let q: Result[int, str]\n", ""),
  # literals
  ("x = 0644\n", ""),
  ("x = 08\n", "invalid octal"),
  ("x = 0x1Fu + 5ull + 1.5f\n", ""),
  ("x = 'a'\n", ""),
  ("x = U'\\u{e9}'\n", ""),
  ("x = \"unterminated\n", "unterminated string"),
  ("x = \"a #{b ? c : d} e\"\n", ""),
  ("x = \"#{v:.2}\"\n", ""),
  ("x = \"#{f(\"s\")}\"\n", ""),
  ("x = c\"raw\"\n", ""),
  # layout
  ("\tx = 1\n", "tabs"),
  ("fn f()\n  x = 1\n    y = 2\n", "unexpected indent"),
  ("fn f()\nx = 1\n", "has no body"),
  ("  x = 1\n", "unexpected"),
  ("if a\n  b\nelse\n  c\n", ""),
  ("if a\n  b\nelse if c\n  d\nelse\n  e\n", ""),
  ("if a\n  b\nelse\n  if c\n    d\n  e\n", ""),
  ("fn f()\n  x\n  do\n    let y = 1\n    y\n  z\n", ""),     # a scope of its own   # an if inside else, followed by more statements
  ("let v = if a\n  b\nelse\n  c\n", ""),
  ("x = a\n  |> f()\n  |> g()\n", ""),
  ("f(a,\n  b)\n", ""),
  ("each(fn(x)\n  y = x\n  z(y))\n", ""),
  ("each(fn(x)\n  y = x\n  z(y), 2)\n", ""),
  ("test \"name\"\n  x = 1\n", ""),
  ("unless a > b\n  x = 1\n", ""),
  ("match v\n  | ok(x) => f(x)\n  | err(e) =>\n    g(e)\n    h()\n", ""),
  ("match v\n", "arms"),
  ("macro m(a)\n  quote\n    $a + $(a)\n", ""),
  ("@nogc\nfn f(a: int32_t*): int64_t = 1\n", ""),
  ("class A < B\n  x: int = 0\n  fn f(self)\n    return\n", ""),
  ("defer unsafe free(p)\n", ""),
  ("import c \"stdio.h\" as io\nimport std/math\n", ""),
]

var failed = 0
for (src, want) in cases:
  var got = ""
  var tree: Node = nil
  try: tree = parseModule(src)
  except TexelError as e: got = e.msg & " " & e.hint
  if want.len == 0:
    if got.len > 0:
      echo "FAIL (expected to parse): ", src.escape, "\n   error: ", got
      inc failed
    else:
      let printed = printNode(tree)
      var again: Node
      try: again = parseModule(printed)
      except TexelError as e:
        echo "FAIL (printed text does not parse): ", src.escape, " -> ", printed.escape, "\n   ", e.msg
        inc failed
        continue
      if dump(again) != dump(tree):
        echo "FAIL (tree changed): ", src.escape, "\n   ", dump(tree), "\n   ", dump(again)
        inc failed
  elif want notin got:
    echo "FAIL (expected error containing '", want, "'): ", src.escape, "\n   got: ",
         (if got.len == 0: "no error" else: got)
    inc failed
echo (if failed == 0: "all " & $cases.len & " syntax cases pass" else: $failed & " failed")
quit(if failed == 0: 0 else: 1)
