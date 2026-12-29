# Memory safety and the path from easy to fast

Status: **proposal** (2026-12-26). Sections 1, 3 and 4 describe what exists and what was measured. Sections 2, 5, 6 and 7 are
proposals: nothing in them is built. `SAFETY.md` is the earlier survey of other languages, `FROM_C.md` is the same subject seen by a C programmer.

## 1. The goal

1. Prototyping is as easy as in Python or JavaScript: no `free`, no ownership rules to learn.
2. Only the code that is too slow has to change, one function or type at a time.
3. No garbage collector is forced on a program that does not want one.
4. It is very hard to make a memory error or a leak without the compiler or the editor saying something.

## 2. What we can promise (proposed wording)

A compiler cannot find every use-after-free in code with raw pointers, and no compiler knows that a cache which only grows is a leak.
So the promise should be about where mistakes can be, not that there are none:

|    | Promise                                                                                                    | Today                                                                              |
|----|------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------|
| P1 | Code with no `unsafe` of its own cannot corrupt memory                                                     | Holds if every `@trusted` is right (section 5); section 4 is from before          |
| P2 | Every place that can corrupt memory is marked, and one command lists them                                  | Mostly (`check --unsafe-report`)                                                   |
| P3 | A mistake in marked code is caught: at compile time where that is cheap, otherwise by `--safe` at run time | Partly, see section 4                                                              |

Never promised: finding logic leaks (growing containers, an arena that is never reset), or errors inside C libraries at compile time.

## 3. The ladder

One language, four levels. A program mixes them freely; each step down is a local change.

| Level                 | What you write                                       | What it costs              | Safety                   | Status                   |
|-----------------------|------------------------------------------------------|----------------------------|--------------------------|--------------------------|
| 0 Prototype           | `class`, `array`, `str`, `Map`, closures             | counting, cycle collection | checked                  | built                    |
| 1 Cheaper, still safe | `struct`, `ref p: T`, `var p: T`, `weak[T]`, `--opt` | copies you can see         | checked                  | built                    |
| 2 No counting         | `@nogc fn`, `own[T]`                                 | some things you may not do | checked by the compiler  | built, with gaps (below) |
| 3 Manual              | `unsafe`, `alloc`/`free`, `T*`, `Arena`              | you are responsible        | your job, `--safe` helps | built                    |

An example, both versions run on 2026-12-26 (`run --stats -O 2`, then timed three times; i5-3320M):

```
class Particle                        struct Particle
  x: f64                                x: f64
  v: f64                                v: f64

fn step(ps: array[Particle], dt: f64)  @nogc
  for p in ps                          fn step(ps: array[Particle], dt: f64)
    p.x += p.v * dt                      for i in 0..ps.len
                                           ps[i].x += ps[i].v * dt
```

| 100,000 particles, 100 steps | level 0      | level 2      |
|------------------------------|--------------|--------------|
| objects made                 | 100,001      | 1            |
| retains                      | 10,000,100   | 0            |
| time                         | about 0.09 s | about 0.01 s |
| peak memory                  | 8 MB         | 3.5 MB       |

This is the workflow to build tools around: `texelc prof` says where the time is, `--stats` says why, `@nogc` keeps it fixed.

### Keep reference counting; no tracing collector

`DESIGN.md` already decided this, and nothing found since changes it: destruction is at a known point, C can hold a texel object with
no registration, raw memory is never scanned, and every backend behaves alike. It is the same family as Nim's ORC, the model
asked for. A program that uses no counted type pays for no counting. (The cycle collector only exists for types that can reach
themselves, but today every object header is 24 bytes, with or without it.)

Where the speed can still come from, most value first:
1. **`--opt` on by default** (done 2026-12-29 for `-O 2` and above). It removes 68% of the compiler's own retains (`BENCHMARKS.md`). The `l0` example above shows the need:
   10 million retains for a loop that keeps nothing.
2. **Moves at last use and borrowed loop variables.** Lobster reports that ownership analysis removes about 95% of its run-time count
   operations, on the author's own test programs (not measured here).
3. **A better allocator.** `binary_trees` spends 66% of its time in `malloc`, `free` and release; Nim's allocator is 2x faster than glibc's.
4. **`@acyclic`** on a class, as in Nim, for a recursive type the programmer knows is a tree.
5. **Reuse of a just-freed object** (Koka's Perceus), much later.

### Gaps in level 2 (proposals)

- `own[T]` cannot be lent: a function that only reads it takes a copy or a raw pointer. Proposed: `ref p: own[T]`.
- `own[T]` cannot be a field of a struct, an `Option`, or a closure capture.
- `Arena` needs `unsafe` and lets a pointer outlive it (section 4).
- Missing: a **safe pool**. `Pool[T]` with handles made of an index and a generation number (Vale's idea, Goose's `slot_pool` without
  the stale reads): using a freed handle aborts, one allocation, no counts, no `unsafe`. It can be written in texel today as a library.
  This is the recommended next step for level 2, because it needs no new analysis.

OCaml's performance branch (OxCaml) shows the other route: optional, mostly inferred "this value does not escape" annotations that give
stack allocation on a collected language. It fits level 1, but it is a type-system project. Not now.

## 4. Measured: what got through before the changes of section 5 and 6

Since then: calling a helper with a raw pointer needs `unsafe`, `&local` returned is a texel warning, `--safe` reports the double free, and
`return` inside `unsafe` counts. The other rows were not measured again.

Programs run with `build/texelc` on 2026-12-26, Linux, gcc.

| Mistake                                                        | `run`                                 | `run --safe` | `--safe --interp` |
|----------------------------------------------------------------|---------------------------------------|--------------|-------------------|
| `alloc` without `free`                                         | silent                                | caught       | not tried         |
| use after `free`, one function                                 | gcc warning, prints garbage           | caught       | not tried         |
| safe `main` frees through a helper, then reads through another | **silent garbage**                    | caught       | caught            |
| pointer from `Arena`, arena gone                               | **silent garbage**                    | caught       | caught            |
| `c_str(s)` returned, `s` gone                                  | **silent**                            | caught       | **missed**        |
| `&local` returned                                              | gcc warning, exit 0                   | caught       | **missed**        |
| `a.ptr` kept, array grows                                      | **silent**                            | caught       | not tried         |
| double free, block never read                                  | gcc warning, **"survived"**           | **missed**   | caught            |
| `obj as c.void*`, never taken back                             | silent                                | caught       | not tried         |
| recursion too deep                                             | **segfault, no message**              | caught       | not tried         |
| array index, overflow, NULL reference, use after move of `own` | rejected or aborts with file and line |              |                   |

Also found:
- The compiler has **no warnings at all**, only errors. The warnings above are gcc's, leaking through; the language server never sees them.
- `--safe` misses the double free because gcc removes an unused `malloc`/`free` pair. With `-fno-builtin-malloc -fno-builtin-calloc
  -fno-builtin-free` the address sanitizer reports it (checked by compiling the emitted C). `--safe` should pass these.
- `return` inside an `unsafe` block does not count as returning: the function is rejected with "must end with a value". This looks like a bug.

## 5. Close the holes in the interface (built)

**A function with a raw pointer in its parameters or result is itself unsafe to call.** Calling it needs `unsafe`, unless it is marked
`@trusted`, which means "I checked that no argument can make this corrupt memory". This is D's rule (`@system` / `@trusted`). The check is
on signatures only, so it is cheap. Using such a function as a value needs `unsafe` too. A class or struct with a pointer field follows the same idea: outside its own file,
changing any field, or building it with fields given, needs `unsafe`. With this, the three "silent" helper cases above need an `unsafe` the reader can see, and P1 becomes true for
programs, given that each `@trusted` is correct.

Then, per package: `unsafe` in a dependency is an error unless the project's build file allows it (Blood's `allow_ffi` grant).

## 6. Warnings (the first three built)

Built: a severity on diagnostics, shown by `check` and the editor, `--deny-warnings`, `@allow(name)`, unused variable, unreachable code and
returning `&local`; an ignored result became an error. The other rows below are not built. A warning must be nearly always right, or people stop reading them.

| Warning                                                               | How hard                         | What it cannot see                    |
|-----------------------------------------------------------------------|----------------------------------|---------------------------------------|
| ignored `Result` (better as an error)                                 | easy                             |                                       |
| unused variable, unreachable code                                     | easy                             |                                       |
| returns `&local`, `c_str` of a local, or a pointer from a local arena | easy, one function               | a pointer stored in a field or global |
| use after `free`, double free                                         | medium: flow inside one function | through helpers or aliases            |
| `alloc` that is neither freed nor stored nor returned on some path    | medium                           | leaks through containers              |
| pointer into an array used after the array may grow                   | medium                           |                                       |
| `drop` touching another object that can be on its cycle               | medium                           |                                       |

Everything in the right column is `--safe`'s job. So the editor should also offer "run with `--safe`" and `texelc test` should use it by
default: then P3 holds for any code a test reaches.

Also: a stack overflow should print a texel message with file and line instead of a segfault.

## 7. Threads, interpreter, JIT

**Threads** stay as they are: nothing shared, values copied. Moving instead of copying comes later, after Nim's `Isolated[T]`
(`isolate(x)` checks that nothing else refers to the value).

**The future JIT and interpreter** matter for this model, because counting is the known weak point of counted JITs: CPython's and HHVM's
JITs need a dedicated pass to remove count operations and their branches. Texel is well placed:
- retains and releases are already explicit IR instructions, so `--opt`'s removal serves the C backend, the interpreter and the JIT;
  put every count optimisation in the IR, none in a backend;
- types are static. LuaJIT's traces and guards exist mostly to discover types at run time. A simpler method JIT that compiles typed IR may
  get most of the speed at a fraction of the work. This is a judgement, not a measurement: prototype both on three benchmarks before
  choosing;
- LuaJIT's planned 3.0 collector (arenas, quad-colour) is a design document for a tracing collector; its lessons for us are in the
  allocator (size-segregated arenas, bump allocation), not in the tracing;
- a Lua-class interpreter means a register bytecode over unboxed 8-byte slots. The present tree-walker is 70 to 1000 times slower than C
  (`bench/results.md`), Lua about 3 to 70 times.

The C11 output stays the reference: nothing in the model may depend on something only a JIT can do (moving objects, stack maps).

## 8. Order

Done: the `--safe` flags, `return` inside `unsafe`, ignored results, pointer signatures and fields, the array-changed abort, checked `as`, and
the first warnings (details in `PLAN_SAFETY.md`). Left: a stack overflow message, the remaining warnings, `Pool[T]`.

## To decide

- Should `Arena.alloc` become safe (checked handles) or stay a level 3 tool? Recommended: stay, add `Pool[T]`.

## Sources

- In this repository: `DESIGN.md` (memory model), `CYCLES.md`, `BENCHMARKS.md`, `SAFETY.md`, `bench/results.md`.
- Lobster: <https://aardappel.github.io/lobster/memory_management.html>
- D: <https://dlang.org/spec/memory-safe-d.html>
- Nim: <https://nim-lang.org/docs/mm.html>, `doc/manual_experimental.md` (Isolation)
- Perceus: <https://www.microsoft.com/en-us/research/publication/perceus-garbage-free-reference-counting-with-reuse-2/>
- OxCaml: <https://blog.janestreet.com/oxidizing-ocaml-locality/>
- CPython JIT: <https://peps.python.org/pep-0836/> (search summary, not read in full)
- LuaJIT collector design: <https://ujit.readthedocs.io/en/latest/public/tut-new-gc.html> (search summary of a mirror)
- Blood, Goose: `~/Code/blood/docs/guide`, `~/Code/goose/docs/tutorial.md`
