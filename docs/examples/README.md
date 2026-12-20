# Draft examples (v2)

Syntax drafts for review. Everything marked `# ?` is a guess. `# expect:` lines are
the expected output, so these can become the test corpus for both backends.
Extension `.texel` is a placeholder.

## Settled (from review)

- C operators and spellings only: `&&` `||` `!`, `else if`, C's bitwise operators,
  `'a'` characters, `NULL`, C literal forms. No `and`/`or`/`not`/`elif`/`nil`.
- Unsigned arithmetic wraps silently, as in C.
- Errors are values (no exceptions).
- Macro syntax: `quote` / `$x`, calls without parentheses, indented block as last argument.
- Indentation-based blocks, no `end` (preferred; `end` only if the parser proves too painful).

## Taken from Revo

Everything is an expression with a defined value; one-line bodies; `|` match arms with
`=>`; postfix `?`; `|>` pipes with `_` placeholder; `#{}` interpolation;
`comp` compile-time evaluation; `a..b` excludes b; `#` comments.
Deliberately NOT taken: one numeric type (f64), Revo's mixed falsy list (`0` and ~8
atoms false, `""` and `{}` true), handles instead of pointers, dynamic typing.

## Still to settle

0. (Settled) C's precedence, with an error for ambiguous mixes until parenthesized.
1. (Settled) Checked arithmetic is C23's `ckd_add/ckd_sub/ckd_mul`; `+%` wraps; no `@checked`.
1b. (Settled) `'a'` is a `uint8_t`; `U'é'` is a 32-bit `rune`. `??` and `?:` and `a ? b : c` are in.
1c. (Settled) C type names in source; `int` is `int32_t`; lengths are `size_t`.
1d. (Settled) Ternary vs postfix `?`: postfix touches its operand, ternary has spaces (`try` is the fallback).
1e. (Settled) C spelling unless the parser would need to know which names are types:
    pointers `T*`, `&x`, `*p`, `p->x`; but declarations stay `name: T` (readability) and
    casts stay `x as T`. Still texel-only words: `array[T]`, `str`, `Result[T, E]`.
2. Multi-line closures inside call parentheses (`each(fn(x)` ... `)`): see 03.
3. `fn f(): T = expr` for one-liners. (Inline `if..then..else` dropped: the ternary does it.)
4. `T?` nullable with flow typing; atoms/symbols (`:ok`) as a type for DSLs/macros?
5. Classes: single inheritance? `override`? Interfaces/traits at all?
6. `defer`, `c"..."` literals, `c_str(s)`, `@cabi`, `@nogc`, `@export`.
7. Format specs in interpolation: `#{x:.2}`.
8. Concurrency (Revo-style fibers + channels would need stack switching in C).

Not covered yet: generics syntax, modules/visibility, enums/unions, operator overloading.
