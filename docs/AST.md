# texel syntax tree (draft 1)

The per-kind reference (what each node holds, in which order) is the doc comments in
`selfhost/ast.texel`; this page records the conventions and rules around it.

## Shape

Every node is `kind + text + kids + span (+ flags)`. Macros will receive and build exactly
this, so it stays uniform:

- `text` is a name, an operator or a literal's value. `kids` are sub-nodes in a fixed order.
- An optional child is always present as `Empty`, so positions never shift.
- Operators are nodes, not calls: `Binary(+, a, b)`, `Unary(!, a)`. `|>`, `??`, `?:` are `Binary`.
- Parentheses leave no node; they set the `nfGrouped` flag (only the operator-mix check reads it).
- `Node.lo/hi` are byte offsets into the file. Line and column are derived when printing
  a diagnostic. Nodes made by macros will copy the span of the call that produced them.
- `dump(node)` prints the canonical one-line form, e.g. `Binary(+, Int(1), Binary(*, Int(2), Name(x)))`.
  Two trees are the same program iff their dumps are equal; the tests rely on it.

## Layout (offside rule, applied by the parser)

The lexer makes no indent/dedent tokens. Each token records whether it starts a line and
the column of that line's first token.

- A block is the run of lines indented deeper than its header; it ends at the first line
  with a smaller indent, or at a closing `)` `]` `}` `,`. That last rule is what lets a
  multi-line closure sit inside call parentheses.
- Inside brackets newlines do not end a statement.
- A new line continues the previous expression only if it is indented deeper and starts with
  an infix-only operator (`|>`, `.`, `&&`, `==`, ...). A line starting with `|` is a `match`
  arm and never continues. Operators that can also be prefix (`-`, `*`, `&`) never continue.
- `else` must be at the indent of the line holding its `if`.
- A statement-level call may take an indented block as its last argument:
  `test "name"` / `unless cond` (command call, no parentheses) or `f(x)` followed by a block.

## `?` has three meanings, told apart by spaces

`e?` (touching) propagates an error; `c ? a : b` (spaces around) is the ternary; `T?` in a
type position is nullable. `a?b:c` is an error. `??` and `?:` are single tokens.

## Operator precedence and the mix rule

Precedence is C's, with `|>` lowest, then `?:`/ternary, `??`, `||`, `&&`, range, `|` `^` `&`,
equality, relational, shifts, additive, multiplicative, `as`, prefix, postfix.
A bare mix that C reads differently from most people is an error until parenthesized:

| mix                         | example         |
|-----------------------------|-----------------|
| comparison chain            | `a < b < c`     |
| bitwise with comparison     | `x & 1 == 0`    |
| bitwise with arithmetic     | `a + b & c`     |
| arithmetic with shift       | `1 << n - 1`    |
| different bitwise operators | `a & b \| c`    |
| `&&` with `\|\|`            | `a && b \|\| c` |
| `??` with `&&` / `\|\|`     | `a ?? b \|\| c` |

`ambiguousMix` in `selfhost/parser.texel` is the single definition; the printer uses it to
re-insert parentheses, so any tree prints to code that parses back to the same tree.

## Not decided yet

- Macro hygiene is decided: locals the quote introduces are renamed per expansion (see DESIGN.md, macros).
- User-defined continuation clauses for block macros (`try` ... `catch`).
- Comments are not kept in the tree; `texelc fmt` keeps them because it only touches whitespace; a printer that rewrites tokens would drop them (`texel print` is gone with the Nim driver).
