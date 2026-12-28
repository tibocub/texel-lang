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
