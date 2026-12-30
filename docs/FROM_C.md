# Coming from C: what stays, what changes, what happens behind your back

The rule texel tries to keep: **nothing happens that you did not ask for, and where something does, you can see it and turn it off.**
Every "today" below was run with `build/texelc` on 2026-12-26 unless it points to another document.

## What stays C

Operator spellings and precedence, `a ? b : c`, conditions on integers and pointers, `T*`, `&x`, `*p`, `p->x`, pointer arithmetic (in
`unsafe`), struct layout, value semantics of `struct`, unsigned arithmetic that wraps, `/` and `%` that truncate toward zero,
`static`-like globals, and calling C headers directly.

## What differs, and why

| In C                                   | In texel                                | Today                                            |
|----------------------------------------|-----------------------------------------|--------------------------------------------------|
| `int x;` holds garbage                 | a variable needs a value                | error: "`x` needs an initial value for now"      |
| `if (x = 5)`                           | assignment is not a value               | error                                            |
| `int + long` converts silently         | no implicit conversions                 | error: "mismatched types for `+`"                |
| `x & 1 == 0` surprises                 | mixed precedence needs parentheses      | error                                            |
| signed overflow is undefined           | aborts, in every build                  | `integer overflow at file:line`; `+%` wraps, `+\ | ` saturates |
| out of bounds is undefined             | aborts                                  | file and line                                    |
| any pointer may be `NULL`              | `T` is never null, `T?` may be          | `null reference at file:line`                    |
| `if (s)` on a string tests the pointer | a `str` is not a condition              | error                                            |
| `malloc`/`free` for everything         | `class`, `array`, `str` free themselves | `free` exists only for `alloc`, in `unsafe`      |

### What still behaves like C and may surprise

- Unsigned arithmetic wraps: `var x: u32 = 0; x -= 1` gives 4294967295, and `a.len - 2` on a one-element array gives a huge number,
  because lengths are `usize`.
- `as` never changes a value: `big as u8` aborts when `big` is 300, and `300 as u8` does not compile. `as%` keeps the low bits, as `+%` wraps.

## What happens without you writing it

This is the full list to keep short. Each has a way to see it and a way out.

| Behind your back                                                                              | See it                  | Way out                             |
|-----------------------------------------------------------------------------------------------|-------------------------|-------------------------------------|
| retain and release of `class`, `array`, `str`, closures                                       | `run --stats`, `emit-c` | `struct`, `ref`, `@nogc`, `--opt`   |
| cycle collection, for types that can reach themselves                                         | `run --stats`           | `weak[T]`, `--no-cycles`            |
| `drop` methods run when the last reference goes (in a cycle: at an unspecified time)          |                         | close explicitly: `f.close()`       |
| allocation by `"#{x}"`, `+` on strings, `push`, `new`, closures                               | `run --stats`           | `@nogc` rejects these in a function |
| a `class` or `array` passed to a function or assigned is **shared**, a `struct` is **copied** | the declaration         |                                     |
| a closure copies what it captures                                                             | error if it assigns one |                                     |
| values sent to another thread are deep-copied                                                 |                         |                                     |
| bounds, overflow and cast checks                                                              | `emit-c`                | `+%` for arithmetic                 |

```
struct S
  n: int
class C
  n: int

fn main()
  var a = S(n: 1)
  var b = a
  b.n = 2
  let c = C.new(n: 1)
  let d = c
  d.n = 2
  print("#{a.n} #{c.n}")     # 1 2
```

**The command line.** `fn main(args)` (or `fn main(args: array[str])`) receives it, the program's name first, as `argv` does in C. With `texelc run`, what follows `--` goes to the program (`texelc run tool.texel -- -l`).

## Silent mistakes texel stops

| Mistake                                                      | What happens                                                                                                 |
|--------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| a bare call that drops a result, such as an `err("boom")`    | error `ignored-result`; `let _ = f()` says you meant it, `@discardable` on functions called for their effect |
| changing an array's length inside `for x in a`               | abort                                                                                                        |
| an unused variable, code that can never run, `return &local` | warning; `--deny-warnings`, `@allow(unused_variable)`                                                        |
| handing a helper a bad pointer from safe code                | error `needs-unsafe`; `@trusted` on functions no argument can break                                          |

## Unsafe code

`unsafe` is where C's rules come back. What the compiler and `--safe` do and do not catch there is measured in
`MEMORY_SAFETY.md`, section 4. The short version today: **write `unsafe` code, then run it with `--safe`**; a plain `run` can print
garbage and exit 0.

## The path from prototype to fast

1. Write it with `class`, `array` and `str`.
2. Find the slow part: `texelc prof FILE`, then `run --stats FILE` (objects, retains, checks).
3. In that part only: `struct` instead of `class`, `ref` parameters, `@nogc` so it stays that way.
4. Only if still needed: `unsafe`, `alloc`, arenas, behind a function whose signature has no pointers.

`MEMORY_SAFETY.md`, section 3, has a measured example.
