# The next syntax (agreed 24 December 2026; built 24 December 2026)

This is the syntax we settled on in the review of docs/SURVEY.md. **Built** in the compiler written in texel (`selfhost/`; the frozen Nim compiler does not have it):
everything below (`slice_from(ptr, len)` of Part 8 became `array_from(p, n)`, a copy). The rules are now written down in docs/FEATURES.md; this file keeps the reasoning and the examples.
The code blocks are a proposal file, not one program, so they do not run as they stand. The same inventory program is written in four styles, then each rule has a short section. Part 10 lists what stays as it is.

**Decided:** layout, braces and `;` all optional and mixable (rules L1 to L8, with a new "value never used" error); `|` in match arms optional, a comma for "one of several",
`if` guards, a bare `|` in a pattern is an error; newline instead of comma in parameter and named-argument lists; digit separators, `\` at the end of a line inside strings, `"""` blocks,
`"a" + "b"` folded by the compiler; `if let`; no `a?.b`; lambda result types and `return` in block lambdas; `_` privacy also for fields; `slice[T]` with explicit `a[..]`;
`##` doc comments; `#{}` interpolation kept; tags (`@posix`...) kept for now; `assert`, `test`, `distinct` in the library, `errdefer`, labeled `break` and `select` later.
**Decided at the end:** a line indented deeper than the statement's first line continues it when the statement is a value (`let`, `=`, `return`); under a block header
(`if`, `while`, `for`, `match`, `fn`, a call that takes a block) the deeper line is the body, so there it does not.

```text
# SYNTAX PROPOSAL, for review. This file does NOT run: it uses the new spellings. Nothing in the repo has changed.
# Same program as current.texel in four styles, then one section per rule. "DECIDE" marks what is still open.
# (In parts 3 to 6 some `let` lines are shown at the top level to save space; in real code they sit inside a function.)
# Tags (@posix, @windows, ...) are NOT touched: they stay exactly as today until you have an idea you prefer.

################################################################################
# PART 1. THE RULES FOR BLOCKS, `;` AND `{ }`
################################################################################
#
# L1  Default (layout mode): a block is the indented lines under a header. A newline ends a statement. Same as today.
# L2  `;` ends a statement wherever it is, but it is never required. At the end of a line it changes nothing.
#     In the middle of a line it starts a new statement in the same block:   a(); b()
# L3  `{` where a block would start opens a block, closed by the matching `}`. Braces change ONLY where a block begins and ends.
#     Everything else is the same inside and outside: a newline ends a statement, `;` also ends one, nested blocks may be
#     written with braces OR with indentation, and both can be mixed. A `}` also closes every indented block still open inside it.
#     `else` may follow `}` on the same line. Brace blocks are the way to write a one-line body: `if x { a() }`.
# L4  Where does a statement continue onto the next line? The same rule inside and outside braces. A line continues the one above when:
#       - a `(`, `[` or `{` of the statement is still open, or the line above ends with an operator or `,`
#       - the next line starts with an operator that cannot start a statement (`&&`, `||`, `==`, `.`, `|>`, `?`, `:`, `=>`)
#       - the next line is indented DEEPER than the first line of the statement (so `- b`, `* c`, `(d)` can lead a wrapped line)    <== DECIDE
#     Otherwise the newline ends the statement.
# L5  Inside braces, odd indentation after a finished statement is tolerated (C code is indented every way). Outside braces it stays an error.
# L5b NEW check, needed by L4: a statement that is only a value and does nothing (`- b`, `a + 1`, a bare name) is an error:
#         error: this value is never used (is it the rest of the line above? indent it deeper)
#     Today these compile silently (`-a`, `a + 1`, `a` all pass), which is harmless in layout code and dangerous once a flat `- b` can be a new statement.
#     C compilers warn about it (-Wunused-value). Calls, assignments, `defer`, macro calls and `drop` are not "no effect".
# L6  A header with its body on the same line and no braces is an error, with the fix in the message:
#         if x print "a"    ->  error: put the body in `{ }`, or on the next line, indented
#     (this also removes the `if c a; b` question: is `b` in the body or not? With braces it is written down.)
# L7  After `=>` and after a lambda's `)`, a `{` opens a block. A map literal there needs parentheses: `=> ({"a": 1})`.
#     A `{` anywhere else in an expression is a map literal, as today.
# L8  Comments (`#`) still run to the end of the line. `\` is not a line continuation (see part 4 for strings).

################################################################################
# STYLE A: pure layout (no braces, no `;`). Changes from today are marked  <== NEW
################################################################################
import std/str

enum Kind
  Tool
  Food(days: int)

struct Item
  name: str
  qty: int = 1
  kind: Kind

class Shelf
  items: array[Item] = []

  fn add(self, it: Item)
    self.items.push(it)

  fn count(self): int
    var n = 0
    for it in self.items
      n += it.qty
    return n

## Describes one item on a line.                                  <== NEW: `##` is a doc comment (attached to the next declaration)
fn describe(it: Item): str
  let tag = match it.kind
    Tool => "tool"                                                # <== NEW: the leading `|` is optional...
    Food(d) => "food, #{d} days"                                  #     ...the old spelling stays valid, so nothing needs migrating
  return "#{it.qty} x #{it.name} (#{tag})"

fn parse_line(                                                    # <== NEW: newline instead of comma in a parameter list
  line: str
  default_qty: int = 1                                            #     (commas stay legal: `default_qty: int = 1,` is fine too)
): Result[Item, str]
  let parts = line.split(",")
  let name = parts[0].trim()
  var qty = default_qty
  if parts.len > 1
    let n = parse_int(parts[1].trim()) ?? -1
    if n < 0
      return err("bad quantity in: #{line}")
    qty = n as int
  if parts.len > 2
    let days = parse_int(parts[2].trim()) ?? 0
    return ok(Item(name: name, qty: qty, kind: Kind.Food(days: days as int)))
  return ok(Item(name: name, qty: qty, kind: Kind.Tool))

fn main()
  let shelf = Shelf.new()
  for line in ["hammer,2", "apple,5,7", "pear,many"]
    match parse_line(line)
      ok(it) =>
        shelf.add(it)
        print(describe(it))
      err(msg) =>
        print("error: #{msg}")
  print("total #{shelf.count()}")

################################################################################
# STYLE B: braces everywhere, written the C way (the `;` are optional: delete them all and it still means the same). Same program.
################################################################################
enum Kind { Tool; Food(days: int) }

struct Item {
  name: str;
  qty: int = 1;
  kind: Kind
}

class Shelf {
  items: array[Item] = [];

  fn add(self, it: Item) { self.items.push(it) }

  fn count(self): int {
    var n = 0;
    for it in self.items { n += it.qty }              # no `;` needed anywhere: a newline ends a statement here too
    return n
  }
}

fn describe(it: Item): str {
  let tag = match it.kind {
    Tool => "tool"                                    # arms end at the newline, or at `;` on one line
    Food(d) => "food, #{d} days"
  }                                                   # `;` after it would be allowed, never needed
  return "#{it.qty} x #{it.name} (#{tag})"
}

fn parse_line(line: str, default_qty: int = 1): Result[Item, str] {
  let parts = line.split(",");
  let name = parts[0].trim();
  var qty = default_qty;
  if parts.len > 1 {
    let n = parse_int(parts[1].trim()) ?? -1;
    if n < 0 { return err("bad quantity in: #{line}") }
    qty = n as int
  }
  if parts.len > 2 {
    let days = parse_int(parts[2].trim()) ?? 0;
    return ok(Item(name: name, qty: qty, kind: Kind.Food(days: days as int)))
  }
  return ok(Item(name: name, qty: qty, kind: Kind.Tool))
}

fn main() {
  let shelf = Shelf.new();
  for line in ["hammer,2", "apple,5,7", "pear,many"] {
    match parse_line(line) {
      ok(it) => { shelf.add(it); print(describe(it)) }
      err(msg) => print("error: #{msg}")
    }
  }
  print("total #{shelf.count()}")
}

################################################################################
# STYLE C: mixed (what you described). Layout everywhere; braces only to keep several statements on one line.
################################################################################
fn main()
  let shelf = Shelf.new()
  for line in ["hammer,2", "apple,5,7", "pear,many"]
    match parse_line(line)
      ok(it) => { shelf.add(it); print(describe(it)) }            # one line, braces, `;` between statements
      err(msg) => print("error: #{msg}")
  print("total #{shelf.count()}"); print("done")                   # `;` mid-line starts a new statement (L2)
  if shelf.count() > 5 { print("big") } else { print("small") }     # braces, `else` after `}` on the same line (L3)

################################################################################
# STYLE D: layout INSIDE braces, and wrapped lines (this is what you asked: braces and `;` impose nothing on what is inside)
################################################################################
fn total(items: array[Item]): int {
  var n = 0
  for it in items                                 # a layout block inside braces: the `}` of the function closes it
    n += it.qty
  return n
}

fn wrapped(a: int, b: int): int {
  let x = a
      - b;                                        # deeper than `let`: continues the line above (L4), C-style wrapping works
  let y = a +
    b                                             # trailing operator: continues
  let z = a
    && b                                          # leading binary-only operator: continues
  return x + y
}

fn risky(a: int, b: int): int {
  let x = a
  - b;                                            # flat: a NEW statement, and it does nothing
  return x                                        # ^ error: this value is never used (is it the rest of the line above? indent it deeper)
}

################################################################################
# WHAT IS REJECTED, AND THE MESSAGE
################################################################################
#   if x print "a"                  error: put the body in `{ }`, or on the next line, indented
#   fn f() { let a = 1             error: this `{` is never closed (points at the `{`)
#   fn f() { a() b() }             error: expected a newline, `;` or `}` after the statement `a()`   (two statements on a line need the `;`)
#   match c { 1 | 2 => "low" }     error: `|` is not "or" in a pattern: write `1, 2 =>`
#   elif                           means `else if` (added later, on request)
#   elsif / elseif                 error: write `else if` (or `elif`)
#   else with no `if` before it    error: `else` has no `if` before it

################################################################################
# PART 2. MATCH: leading `|` optional, comma for "one of several", `if` guards
################################################################################
fn size(n: int): str
  return match n
    0 => "none"
    1, 2, 3 => "few"                  # was `| 1 | 2 | 3` (which meant 1 bit-or 2 bit-or 3 = 3). 0 of 440 arms in the repo did that.
    x if x < 100 => "some"            # guard: the arm is taken only if the condition holds
    _ => "many"
# the `|` still works, so this is also valid:
#     | 0 => "none"
#     | 1, 2, 3 => "few"

################################################################################
# PART 3. LONG PARAMETER AND ARGUMENT LISTS: a newline can replace the comma (only for parameters and NAMED arguments)
################################################################################
fn render(
  title: str
  width: int = 80
  center: bool = false
): str
  return title

let r = render(
  title: "hello"
  width: 40
)
# Positional arguments and array elements keep their commas: `[1` newline `-2]` could be one element or two.
# Commas are still allowed on every line, so `title: str,` is fine.

################################################################################
# PART 4. STRINGS AND NUMBERS (spelling only; `#{}` stays)
################################################################################
let big = 1_000_000                   # digit separators
let hex = 0xFF_FF
let msg = "one two \
           three"                      # `\` at the end of a line INSIDE a string: skip the newline and the next line's indentation -> "one two three"
let text = """
  first line
    second line, indented by two more
  """                                  # a block: the indentation of the closing quotes is removed; no newline at the start or end -> "first line\n  second line, indented by two more"
let both = "ab" + "cd"                 # two constants: the compiler joins them, no run-time work
# NOT added: "ab" "cd" (adjacent literals): in a list a forgotten comma would silently join two strings.
# NOT added: `\` at the end of a code line (needs AltGr on AZERTY and QWERTZ; a space after it breaks the line silently).

################################################################################
# PART 5. UNWRAPPING A VALUE: `if let`  (DECIDED)
################################################################################
# if let some(v) = o
#   print("#{v}")
# else
#   print("none")
# Works for any pattern the `match` accepts (`ok(v)`, `Kind.Food(d)`), and `else if let` chains. `match` stays for several cases.
# `if some(v) = o` was considered and rejected: `=` in a condition is C's `==` typo, and `if v = o` would bind silently.
# Dropped: `a?.b` (optional chaining). `a ? b : c`, `a ?: b` and `a ?? b` are NOT affected. The conflict is with the POSTFIX `?` that
#   returns early from an error (`parse(x)?`): `n.next?.v` already means `(n.next?).v` and fails today with "`?` needs a Result, found N?".

################################################################################
# PART 6. CLOSURES: result type and `return`
################################################################################
let inc = fn(x: int) x + 1                      # as today: one expression, the type is inferred
let inc2 = fn(x: int): int x + 1                # NEW: the result type can be written, before the body
let clamp = fn(x: int): int
  if x < 0
    return 0                                    # NEW: `return` works in a block lambda (today: "this function returns nothing")
  return x
# Without a written type, a block lambda that uses `return` takes the type of its return values (they must all agree).
# Capture stays by COPY; assigning to a captured name says: "`n` is copied into the closure; to change shared state, capture a class or an array".
# A top-level `var` with a call as its initialiser says: "a top-level `var` needs a constant: set it at the start of `main`".

################################################################################
# PART 7. PRIVACY: a leading `_` followed by a LETTER is private to the file, for fields too
################################################################################
class Account
  _balance: int = 0                             # other files cannot read or write `a._balance`, or build `Account(_balance: 5)`
  owner: str                                    # public
# Tuple fields `_0`, `_1`, ... stay public (the `_` is followed by a digit). Compiler-written code (copy for threads, drop) is exempt.
# Other levels (library-internal, subclass-visible) come later as attributes: `@internal`, `@protected`.

################################################################################
# PART 8. SLICES: a view of part of an array  (DECIDED)
################################################################################
fn sum(xs: slice[int]): int
  var t = 0
  for x in xs
    t += x
  return t

fn demo()
  let a = [1, 2, 3, 4, 5]
  print("#{sum(a[1..3])}")                      # a[1..3] is a slice of elements 1 and 2 (end excluded, like ranges): 5
  print("#{sum(a[..])}")                        # the whole array as a slice
  let s = a[2..]                                # from 2 to the end;  a[..2] is up to 2
  s[0] = 99                                     # writes THROUGH the view: a[2] is now 99 (like a pointer)
  print("#{s.len}")
  let word = "hello"[1..3]                      # on a `str` it gives a `str` ("el"), sharing the bytes
# In C: a struct { T *ptr; size_t len; } (the compiler also keeps the array alive, see below).  DECIDED:
#  - `sum(a)` is an error for a slice parameter: write `sum(a[..])` (explicit, no hidden conversion).
#  - a slice holds a counted reference to its array plus offset and length, so it can never point at freed memory.
#    If the array shrinks below the slice's end, the next access aborts with a clear message.
#  - `slice_from(ptr, len)` inside `unsafe` makes a slice of raw C memory; it owns nothing.   NOT BUILT: a slice's base is a counted texel array (so it survives the array growing),
#    and a raw view would need a second form of slice or a borrowed array. DECIDED: not built; `array_from(p, n)` copies C memory into an array instead.

################################################################################
# PART 9. ASKED FOR, BUT NOT ADDED AS SYNTAX (kept in the library, as you said)
################################################################################
# assert    -> a macro in std, like `assert_eq` in docs/examples/05_macros.texel:   assert x > 0     (message: "assertion failed: x > 0 at file:line")
# test      -> a macro in std, already sketched in 05_macros.texel:                  test "adds"  then an indented block.
#              `texel test` needs the macros to register their tests: TO CHECK that macros can do that (compile-time state).
# distinct  -> a one-field struct:  struct UserId  /  v: int   (the same size in C, never mixed with an int); operators are functions we already have.
# errdefer  -> not added until a program needs it (objects free themselves; it mostly matters for raw `alloc` in `unsafe`).
# labeled break -> not added until a program needs it (a nested function with `return` does it today).
# select    -> with the concurrency work.

################################################################################
# PART 10. UNCHANGED: tags (kept exactly as today until you decide), names, comments, interpolation
################################################################################
@posix
fn temp_dir(): str
  return "/tmp"
@windows
fn temp_dir(): str
  return "C:/Temp"
# `name: type` declarations, `fn`, `#` and `#[ ]#` comments, `#{x}` interpolation, `else if`, `a ? b : c`, `a ?: b`, `a ?? b`, `x?`: no change.
```
