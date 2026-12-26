# Plan: the first safety work

Agreed 2026-12-26 from `MEMORY_SAFETY.md`: D's rule with `@trusted`, and the order of work.

## Rules

- **C's defined behaviour is the reference, and nothing may rely on undefined behaviour**, neither in texel's semantics nor in the C it
  writes. Unsigned arithmetic therefore keeps wrapping, `usize` included (`a.len - 2` on a short array is a large number).
- **To do once texel has project files and packages: a dependency needs explicit permission to use `unsafe` and `@trusted`.** Until
  then both are allowed everywhere and `check --unsafe-report` lists them.

## Before starting

- Work directly on the compiler only when no one else is: wait for other workers, no parallel branch (the code is too tightly bound).
- The other worker's changes are committed (at planning time: `selfhost/cimport.texel`, `bootstrap/texelc.c`, tests, `README.md`).
  `bootstrap/texelc.c` is generated: never merge it, regenerate it.
- One `tests/run.sh --quick` on the clean tree, so later failures are known to be ours.

## Rule for every stage that changes the language

The compiler and `std/` must still build from the seed. So: (1) teach the compiler the new form, `make seed`; (2) migrate `selfhost/`,
`std/`, tests and examples; (3) turn the error on. One commit per step, each with tests in `tests/texelc/` (`# expect:` and
`# expect-error:`), `FEATURES.md` and the seed up to date.

## Diagnostics that tools can act on (part of stages 4 to 6, built first)

Agreed: the REPL, the compiler and the editor plugins must be able to recognise these cases and suggest a fix. So every new error
carries, besides its message:
- a stable code (`ignored-result`, `needs-unsafe`, `pointer-field`, `cast-may-lose-data`), so tools never match on message text;
- suggested fixes as text edits (byte range and replacement), which the terminal prints, the LSP offers as code actions and the REPL can show.

A fix that keeps the program as safe as before (such as `let _ =`) may be offered first. Adding `unsafe`, `@trusted` or `as%`
is never applied automatically: the suggestion says what the programmer has to check.

This is the first half of stage 7 (`diag.texel`, `langserver.texel`); severities and warnings stay there.

## Done

Stage 7 (2026-12-26): warning severity, `--deny-warnings`, `@allow`, the editor, and `unused-variable`, `unreachable-code`, `escaping-local`
(only `return &local`; a pointer from a local arena or `c_str` of a local is not found). Still open: unknown `@name` warning, the
use-after-free and leak warnings of MEMORY_SAFETY section 6, and warnings in the REPL.

Stage 6 (2026-12-26): `as` checked, `as%` wraps. A cast on a path no test runs can now abort where it used to wrap. Found on the way:
`Rng.range` over more than half of `int` computed with a negative number. Cost on `bench/`: within a few percent,
except `fib`, about 15% slower although its own generated C is unchanged (only code outside the loop gained checks).

Stage 5 (2026-12-26): the pointer-signature and pointer-field rules. Choices made while building it: taking a raw function as a value needs
`unsafe` (so calls through function values need no check); building a pointer-holding type from nothing needs no mark; `@trusted` may be written
on a type and lifts only the building rule (`Arena.new(cap:)`); in generics only a written `T*` counts.

Stage 4 (2026-12-26): ignored results are errors, `let _ =` discards, `@discardable`, diagnostics carry a code and fixes (LSP quick fix). Two choices
made while building it: a `Result` is never discardable, and imported C calls are exempt. Found on the way: eight writes of the compiler's own files
ignored failure; `box(v)` as a bare statement generated C that did not compile; **an unknown `@name` is silently a switched-off tag, so a misspelled
attribute removes the declaration** (open: should an unknown tag not passed with `--tag` be a warning? Stage 7).

Stages 1 to 3 (2026-12-26). Also fixed: `selfhost/vm.texel` read floats through a cast pointer (undefined behaviour in C).
Still open for the "no undefined behaviour" rule: a pointer cast in a user's `unsafe` code can break C's strict-aliasing rule; decide whether
the generated C is compiled with `-fno-strict-aliasing` or such casts are rejected.

## Stages

| # | Work | Where | Done when | Size |
|---|---|---|---|---|
| 1 | `--safe` passes `-fno-builtin-malloc -fno-builtin-calloc -fno-builtin-free` | `texelc.texel` (near line 386) | the unused-block double free is reported | tiny |
| 2 | `return` inside `unsafe` ends a function | `check.texel` (the "must end with a value" check) | `unsafe` + `return p` compiles; also try `do` and nested blocks | small |
| 3 | Array changed while a `for` walks it: abort | `check.texel` (next to the `Map` check, line 3614) | push and pop inside the loop abort on all three backends; measure `bench/` before and after | small |
| 4 | Ignored results are errors; `let _ =` discards; `@discardable` | `check.texel` (next to "never used", line 4081), `parser.texel` | a bare `f()` returning a value is an error | medium: the migration is the work |
| 5 | Pointer signatures need `unsafe` to call, or `@trusted` | `check.texel`, `parser.texel`, unsafe report | the "safe `main`" probes are rejected | medium: about 28 signatures in `std/` and `selfhost/` |
| 6 | Checked `as`, wrapping `as%` | `lexer`, `parser`, `check`, `backend_c`, `vm`, `runtime/rt.h` | `300u64 as u8` aborts, `as%` gives 44 | large: 1016 integer casts to live through |
| 7 | Warning severity, `--deny-warnings`, `@allow`, LSP; then unused variable, unreachable code, escaping local pointer | `diag`, `check`, `texelc`, `langserver` | warnings show in `check` and the editor | large |

Later, each needs its own design: `--opt` by default (after it has had a soak run of the whole suite), `Pool[T]`, stack overflow
message (platform code, not ISO C), per-package `unsafe` permission (needs a project file), moving values between threads.

1 to 3 are independent. 4, 5 and 6 each rewrite many call sites in `selfhost/`, so do one at a time.

## Stage details

**4, ignored results.** Every non-`void` result. No `discard` keyword: `let _ = f()` already works. First list the sites (make it an
error locally, build), then decide per function between `@discardable` and `let _`. A `Result` should almost never be `@discardable`.
Macros and the REPL (which echoes values) need their own tests.

**5, `@trusted`.**
- The rule reads the *declared* signature: a `T*` or `c.void*` parameter or result, also inside `array`, `Option`, tuples, `fn(...)`.
  A generic `fn f[T](x: T)` used with a pointer type stays safe: its body cannot dereference a `T`.
- It holds for methods, interface methods and function values of such a type.
- `@trusted` changes only the callers: the body still writes `unsafe` blocks. `check --unsafe-report` lists `@trusted` functions.
- Imported C calls already need `unsafe`.

**6, checked `as`.**
- Checked: integer to a narrower integer, signed to unsigned and back. Float to integer already aborts. Pointer to and from `u64` is
  exempt. A constant that does not fit is a compile error.
- The risk is code that truncates on purpose (hashing, the interpreter's 8-byte slots). Run the whole suite, `bench/` and the
  bootstrap with the check on, and change each abort to `as%` only after reading it.
- A cast on a path no test runs will abort later. Say so in the change notes, and measure the run time cost on `bench/`.

## Open questions

1. **Decided:** for a struct or class with a pointer field (`Arena` is one), building it or assigning any of its fields needs `unsafe`,
   except in the file that declares the type. Error code `pointer-field`. All fields, because the compiler cannot know which one is the length.
2. `drop` methods and `fnptr` callbacks with pointer parameters: who is the caller? Proposed: C is; no mark needed.
