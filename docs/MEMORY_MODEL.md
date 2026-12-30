# A simple, safe, fast memory model: what Goose does, and what Texel should do

Study of 2026-12-27, from Goose's sources and docs (`~/Code/goose`, commit 6a4acbf2). Nothing here is built.

## Bug found while writing this (fixed)

A `ref` or `var` argument inside an array or class object dangled if the call grew the array or dropped the object; `a[0] = grow(a)`
did too. No `unsafe` was involved. Now such a call holds the array or object and, if it may resize an array of that element type,
passes a copy of the element and writes it back afterwards. Two consequences, only visible when the callee also reaches the same
element another way: it sees the old value there until it returns, and the copy then overwrites its change. If the callee removed
the element, the program stops with "index out of bounds". Test: `tests/texelc/lent_places.texel`.

## How Goose manages memory

- **No heap for language data.** Every growable array gets its own *data stack*: a reserved range of addresses (2 GB by default), filled
  by bumping a top pointer. Pages get memory when first touched (`mmap` on Linux and macOS; `VirtualAlloc` with a fault handler on
  Windows). The data never moves, so a reference stays valid while the array grows.
- **Freeing** is resetting the top when the scope ends. The compiler assigns each live growable value a stack number at compile time.
- **Values are built where they will live**: a function that returns an array writes straight into the caller's.
- **Safety is a compile-time analysis.** Each reference carries the variables it may point into ("roots"); a store needs every root to
  outlive the destination; `pop`/`clear` need no live reference; recursion has its own rules. Each function is checked again for each
  combination of argument types and roots.
- **What it needs from the language:** the whole program at once, and no escaping closures, no function pointers, no dynamic dispatch
  beyond enum tags (tutorial, section 18).

## Feature by feature

**Portable, and independent of Goose's checker** (we can build these):

| Feature                                                 | Note                                                                                     |
|---------------------------------------------------------|------------------------------------------------------------------------------------------|
| arrays that grow without moving                         | a small shim over `mmap`/`VirtualAlloc`; see below                                       |
| fixed `T[k]` and bounded `T[..k]` arrays, stored inline | plain C                                                                                  |
| building a returned value in place                      | a compiler optimisation                                                                  |
| removing bounds checks the compiler can prove           | compile time only; Goose's pass is about 5,500 lines, a first version can be far smaller |
| links as offsets; save and load as bytes, verified      | plain C                                                                                  |
| threads that share nothing; parallel loops              | pthreads or Win32                                                                        |
| reusable slots (pools)                                  | plain C; Goose lets a stale reference read the new value                                 |

**Immature, or not worth reimplementing:**

| Feature                                                        | Why                                                                                                                                                                                                                                         |
|----------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| the compile-time lifetime checker                              | about 27,700 lines of type checking; soundness fixes are still landing (project started 2026-08-27, 1,733 commits, 521 in the last month); **cannot be carried over to Texel**, which has escaping closures, function values and interfaces |
| whole-program stack assignment, and its recursion restrictions | tied to the checker                                                                                                                                                                                                                         |
| WebAssembly                                                    | a proposal, not implemented (`docs/design/wasm.md`)                                                                                                                                                                                         |
| coroutines, child threads                                      | research notes, partly built                                                                                                                                                                                                                |

On this machine 29 of 35 samples built. One failure was a link error in the C-calling sample, five were graphics samples whose
libraries did not configure. Their output was not compared.

## Arrays that do not move are not hard

Measured: 20 million `u32`, `gcc -O3`, milliseconds.

|                         | push  | 5 indexed sums                        | 20 M random reads |
|-------------------------|-------|---------------------------------------|-------------------|
| `realloc` (moves)       | 42-61 | 9-10                                  | 322-339           |
| reserved addresses      | 31-34 | 9-12                                  | 316-330           |
| doubling chunks (ISO C) | 66-68 | 513-514 (31 if walked chunk by chunk) | 460               |

Reserved addresses cost nothing. Where there are none (wasm, small machines), allocate the whole declared capacity at once. So the type
needs a capacity, or a default per target. This corrects `GOOSE_IDEAS.md`, which said it needs more than ISO C.

## Proposal: no borrow checker

Make the unsafe situation impossible to write, instead of analysing for it.

| Level                  | What                                                  | Why it is safe                                                                            | Speed            |
|------------------------|-------------------------------------------------------|-------------------------------------------------------------------------------------------|------------------|
| 1. counted (today)     | `array`, classes, slices                              | counting and bounds checks                                                                | counting; checks |
| 2. **grow-only array** | never moves, has a capacity, **no `pop` or `remove`** | an element reference holds the array (counted) and nothing can move or remove the element | direct pointer   |
| 3. inline values       | structs, `T[k]`, `T[..k]`                             | copied, or passed as `ref`/`var`, which cannot be stored                                  | C                |
| 4. `Pool[T]` handles   | for data that is deleted                              | a stale handle stops the program                                                          | a check per use  |
| 5. `unsafe`            | raw pointers                                          | the programmer                                                                            | C                |

Level 2 gives most of what Goose's users do with references (builders, trees, parsers, entity lists) with no lifetimes to learn.
Emptying such an array for reuse is allowed when nothing else refers to it, checked when run. It is the same check as `move`.
What we give up against Goose: memory is counted rather than freed by scope, and nothing is proven at compile time beyond the types.

## C output in two modes

One emitter, two settings, same behaviour: checks stay in both. *Readable* leaves out `#line` markers and redundant casts and uses
short helper names; *fast* gives the C compiler what it needs to vectorize (see `bench/threads/README.md`). Keep common patterns under
test by looking at the C and the assembly.
