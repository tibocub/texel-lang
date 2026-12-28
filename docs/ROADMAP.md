# Roadmap

Kept so nothing is forgotten; the order is not fixed.

## Next
- **Resource measurement:** `--measure` is built. To add: the interpreter and JIT, generators, std functions on request.

## Later
- **Struct-side OOP** ("better than C"): interfaces for structs resolved at compile time, embedding, cleanup at scope end.
- **Threads:** hand data over without copying, parallel loops (ideas in `GOOSE_IDEAS.md`).
- **Texel's own REPL:** a server and client, so an editor can drive it.
- **I/O:** timeouts, UDP, TLS, standard input as a stream, `buffer(n)` for streams.
- **Interpreter:** redesign it for speed once the language is stable and the JIT is good. Do not tune the tree walker
  before then. Known costs: about 37 us per stream item and 320 us per task.

## The shortest path from std to C

Rule: importing a std module should cost the same as calling the C library by hand. Compiled, a thin wrapper already costs
nothing. Under `--jit` and `--interp` nothing inlines (TinyCC never does), so what a std function does is what runs.

Measured 2026-12-28, std against the C call:

| | compiled | jit | interp |
|---|---|---|---|
| `math.sqrt` (thin wrapper) | same | 1.15x | 2x |
| `str.find` (loop in Texel) against `strstr` | 0.12 s against under 0.01 s | 24x | over 2000x |

`str.find`, `str.rfind` and `str.repeat` have since moved into the runtime (C, `memchr`/`memcmp`/`memcpy`): `find` is now
on par with `strstr` compiled, and the same code serves the interpreter. `join` (behind every `"#{...}"`) and `StringBuilder.add` copy in one go too, which brought
`std/json` and file writing to about 1.4x C. `std/fs` itself was not the cost.

- Now: a std function calls the C library where C has the job (`memchr`, `memcmp`, `memcpy`), with no copy or allocation on
  the way. Keep it ISO C and safe with NUL bytes inside a `str`.
- Later, with the new interpreter and JIT: std functions are known to them, as LuaJIT's library functions and FFI calls
  are, so a call goes straight to the C code and can be inlined.

## Compiler optimisations (before any new ownership rules)

The C backend keeps every check but does it once where it can:
- A loop that reads through pointers it never changes tests them for `NULL` before it starts.
- An innermost `for` over a range that calls nothing, indexing local arrays by `a * i + b`, tests the first and last index
  (and each step of computing them) before it starts, then runs bare; otherwise it runs checked, failing as before.
  `matmul`: 2.6x C to 1.1x (2026-12-28).

Next, in order: the same for loops that call pure functions (`sqrt`, as in `nbody`) and for arrays held in fields;
`for i in 0..a.len` with arithmetic on `i`; fewer retains and releases; objects that never escape on the stack.

## Design debts (found 2026-12-28)

Decide soon, since code written now depends on it:
- **Lengths are unsigned.** `.len` is `usize`, so `a.len - 1 >= 0` is true for an empty array (it wraps), `i - 1` at 0 gives an
  "index out of bounds", and an `int` counter can't be compared with a length without `as int`.
- **Two spellings of size:** `.len` on arrays and `str`, `.length()` on other types, `.count` on `Map`.

Can wait:
- A missing method says "a method call on a array[T] is not supported by the compiler yet"; it should name the method.
- In the interpreter and the JIT a thread shares the starter's globals; compiled, it gets its own copies.
- Generic functions take no named or default arguments; `for a, b, c in` over an array of tuples is not supported.
