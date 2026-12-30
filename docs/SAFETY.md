# Memory safety: what C-inspired languages tried, and what texel takes

Status: survey and plan (2026-12-23). Facts marked **(read)** come from a source I read in this project (links at the end); **(memory)** means written
from memory and worth re-checking before relying on it. Search results were mostly blogs, mirrors and papers, so check the language's own docs before
copying a detail.

## 1. What "safe" means, and where texel stands

| Kind of error                                            | Texel today                                                                                                                 | How                                                    |
|----------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------|
| Out-of-bounds access                                     | aborts with file and line                                                                                                   | bounds checks, always on                               |
| Null dereference                                         | prevented by the type (`T` is never null, `T?` must be checked) and aborts on a bad `as`                                    | types plus checks                                      |
| Integer overflow, bad shift, division by zero            | aborts (`+%` wraps, `+\                                                                                                     | ` saturates, on purpose)                               | checks, always on |
| Use after free                                           | impossible in safe code, if the compiler is right                                                                           | counted references, and the caller holds what it lends |
| Data race                                                | impossible: threads share nothing, data is copied between them                                                              | isolation by construction                              |
| Raw pointers, C calls, `str_from`, `c_str`, array `.ptr` | only inside `unsafe` (eight cases tried, all rejected outside it)                                                           | the checker                                            |
| Leak from a reference cycle                              | freed by the cycle collector (built 2026-12-23; `--no-cycles` turns it off); only a cycle closed through `own[T]` is missed | trial deletion, section 4                              |
| Compiler bugs in the lowering                            | three use-after-free bugs found and fixed in safe code so far                                                               | the IR verifier now checks the rules they broke        |

Rust does not promise "no leaks" either (`Rc` cycles and `mem::forget` are safe Rust, **(memory)** and widely documented). A cycle collector would let
texel promise that safe code does not leak garbage.

**Correction (2026-12-26):** "use after free impossible in safe code" holds only for counted objects. A function with no `unsafe` can hold and pass a raw
pointer and so read freed memory; see `MEMORY_SAFETY.md`, sections 4 and 5.

## 2. What the others did

| Language                    | Idea                                                                                                                                                                                                                                                                                                                       | Checked when                                                  | Cost                                                 | What texel can take                                                                                                                                                                                          |
|-----------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------|------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Zig**                     | No hidden allocation: every allocator is passed in. `DebugAllocator` (formerly `GeneralPurposeAllocator`) reports leaks with a stack trace per leaked allocation, and detects double free and, with safety on, use after free **(read)**. `defer` runs on every exit; `errdefer` only when the function fails **(memory)** | debug and "release-safe" builds **(read, historical source)** | slower debug builds                                  | leak report with allocation sites (done, 2026-12-22); full stacks; `errdefer`                                                                                                                                |
| **Odin**                    | Manual memory, no GC. An implicit `context` carries the current allocator and logger into every call; arenas, pools and a temp allocator are in the library; `defer`; bounds checks on, switchable per statement **(read)**                                                                                                | bounds: run time                                              | none unless disabled                                 | arenas exist (`std/arena`); an implicit allocator is not wanted: it hides where memory comes from                                                                                                            |
| **D**                       | Three levels: `@safe`, `@trusted` (unsafe inside, safe interface), `@system`; the compiler infers them. `scope`/`return scope` (DIP1000) stop stack references from escaping, only in `@safe` code with a flag **(read)**. GC by default, `@nogc` on request                                                               | compile time                                                  | annotations                                          | a visible "this function contains unsafe" report; a per-module "no unsafe allowed" switch; texel's `@nogc` already exists                                                                                    |
| **Pony**                    | Reference capabilities in the type system make data races impossible even when mutable data is sent in messages; ORCA, its collector, relies on that: each actor collects its own heap, no read or write barriers **(read)**                                                                                               | compile time                                                  | learning cost                                        | texel gets race freedom by copying; a move-only `send(own T)` would avoid the copy (later)                                                                                                                   |
| **Objective-C / Swift ARC** | The compiler inserts retain and release. No cycle collector: break cycles with `weak` (zeroing: it becomes nil when the object dies) or unsafe references; convention: parent to child strong, child to parent weak **(read)**                                                                                             | compile time                                                  | counts                                               | this is texel's model today (`weak[T]`); the gap is the same gap                                                                                                                                             |
| **Checked C**               | Three pointer kinds: `_Ptr<T>` (one object, no arithmetic), `_Array_ptr<T>` (bounds-checked), `_Nt_array_ptr<T>` (null-terminated); legacy functions get *bounds-safe interfaces* (`itype`) so safe code can call them. Spatial safety only; temporal safety is a separate extension **(read)**                            | run time checks                                               | fat pointers                                         | a bounds-safe import: when a C function takes `(T* p, size_t n)`, let the import accept an `array` or a `str` and pass the pointer and length itself, so fewer `unsafe` blocks are needed                    |
| **Cyclone**                 | Safe C dialect (2001-2006): regions (lexical, heap, unique), fat `?` pointers with null and bounds checks, never-NULL `@` pointers **(read)**                                                                                                                                                                              | compile time and run time                                     | fat pointers                                         | texel already has never-null by type; regions are what `std/arena` is, without the compile-time proof                                                                                                        |
| **Fil-C**                   | Memory-safe C and C++: every pointer carries a capability kept outside the address space (InvisiCaps), and a concurrent collector frees memory only when no pointer is left, so a stale pointer can never alias a new object. Every error is a panic **(read, the project's own claims)**                                  | run time                                                      | slower, needs its own clang fork                     | the idea to copy: **errors become panics with a clear message**, and nothing is freed while a pointer exists (texel's counts do this)                                                                        |
| **V**                       | `-autofree`: the compiler inserts frees at compile time for most objects (about 90-100% by its docs); the rest go to a GC. Still marked work in progress in its docs; a third-party review disputes the leak-free claim **(read)**                                                                                         | compile time                                                  | none for what it frees                               | a caution: compile-time freeing without an escape proof is hard; texel's `--opt` is the careful version (it only removes counts it can prove)                                                                |
| **Rust: Miri**              | An interpreter over Rust's mid-level IR that detects undefined behaviour in unsafe code, one execution at a time; it stops at the first problem **(read)**                                                                                                                                                                 | run time, slow                                                | 10-1000x slower **(memory)**                         | texel's interpreter already keeps blocks from `alloc` in a table, aborts on out-of-range use and use after free, and counts leaks: it is a small Miri for texel's `unsafe`. Make it a named mode (section 3) |
| **Nim ORC, CPython**        | Counting plus a backup cycle collector (trial deletion, Bacon and Rajan) **(read in Nim's source earlier in this project)**                                                                                                                                                                                                | run time                                                      | a small check per release, a trace function per type | the plan for texel (section 4)                                                                                                                                                                               |
| **Vale**                    | Generation number per allocation, checked on use **(memory)**                                                                                                                                                                                                                                                              | run time                                                      | slot-reusing allocator                               | kept as an alternative `weak[T]` implementation in `CYCLES.md`                                                                                                                                               |
| **C's own tools**           | AddressSanitizer, UndefinedBehaviorSanitizer, LeakSanitizer, valgrind, ThreadSanitizer                                                                                                                                                                                                                                     | run time                                                      | 2-20x                                                | texel already uses all of them on generated C (`--sanitize`, and the whole test matrix)                                                                                                                      |

## 3. The workflow we want: one flag (built 2026-12-23: `--safe` and `check --unsafe-report`)

You said the target is "a simple flag in the compile command that activates safety checks", like Rust's debug build and Go's `-race`. Proposal:

```
texelc run --safe FILE        # or build --safe
```

`--safe` turns on, in one switch:
- the sanitizers (address and undefined behaviour) on the generated C, so errors in `unsafe` code and in C libraries show up with texel file and line;
- the leak check with allocation sites (`-D TX_LEAKCHECK`), so a leak names where the leaked objects were made;
- the IR verifier (`--verify`), so a compiler bug that breaks the rules is reported as that, not as a crash;
- `-O1`, unless `-O` is given.

It prints one line at the end saying what ran, and what was skipped (the sanitizers do not exist for wasm or mingw targets, and the line says so). With
`--interp` it is the Miri-like mode: the interpreter stops at the first invalid access to memory from `alloc`, and reports leaks.

Not part of `--safe` because they cost nothing and are always on: bounds, null, overflow and cast checks.

Tools to write or wrap as texel's own, in rough order of value:
1. `texelc check --unsafe-report FILE` (built): every `unsafe` block with its function, so the places a human must audit are one command away (blocks in `std/` are counted, `--all` lists them). Still to do: a per-module `@safe` attribute that makes `unsafe` an error there (D's idea).
2. A bounds-safe import (Checked C's idea), so the `(pointer, length)` pairs of C libraries do not each need an `unsafe` block.
3. `errdefer` (Zig): cleanup that runs only when the function returns an error, which fits `Result` and `?`.
4. A test runner and a benchmark runner written in texel (they also let the Nim runners be deleted).
5. Allocation stacks, not only sites, in the leak report (Zig prints a stack for each leaked allocation).
6. `texelc check --lint`: warnings for the cheap, certain mistakes (a result ignored, unreachable code, a name that hides another, a `weak` that is never read). Only certain ones, so a warning is never noise.

Not worth doing: a compile-time warning for "this type can form a cycle". Every recursive type can, and most never do, so it would warn on every tree
(see `CYCLES.md`). The collector is the answer to cycles, not a lint.

## 4. The cycle collector (built 2026-12-23)

Synchronous trial deletion (Bacon and Rajan, as in Nim ORC), per thread, which is simple here because objects are never shared between threads. The
full description, the rules for `drop` methods and the measured cost are in `CYCLES.md`. What differs from the plan I first wrote here:
- no per-type trace function and no table: the generated `drop` function of a type that can be on a cycle has a tracing mode, so there is nothing to
  register; only types that can reach themselves pay (decided at compile time), so most programs pay nothing;
- the flags live in the high bits of the object's weak count; the object's place in the candidate list (`ci`) made the header 24 bytes (it was 16);
- the cost was larger than the "few percent" I hoped for on one kind of program: the compiler (one big live cyclic graph) takes about 15% longer (it was 30% before objects knew their place in the candidate list). A
  program without a recursive type does no collector work, but every object is 8 bytes bigger (the header grew to hold `ci`). Recorded as a known cost, with ideas to make it cheaper, in `CYCLES.md`.

## 5. Order

1. (done) A test that runs the compiler itself under the leak check (`tests/compiler_leaks.sh`, a ratchet: it was never run under any leak tool until 2026-12-23).
2. (done) `--safe`, and `check --unsafe-report`.
3. (done) The cycle collector: the compiler leaked 1,152 objects on its own source and leaks 0 now. See `CYCLES.md` for how it works and what it costs.
4. The directory and file API, then apps (`tq`, a site generator, a tree editor) and the tools above written in texel, with a friction log in `docs/APPS.md`.

## 6. Checking the compiler itself (`tools/safety.sh`)

`--safe` checks one program's run. `tools/safety.sh` looks for bugs in the compiler and runtime, and is meant to be run now and then.

| Step       | What it does                                                                                                               |
|------------|----------------------------------------------------------------------------------------------------------------------------|
| `fuzz`     | random programs that alias and mutate memory (`tests/fuzz_programs.py`); interpreter, `-O1`, `-O3` and `--safe` must agree |
| `rc`       | every wiring of three objects through the reference counting and cycle collector, under ASan and UBSan                     |
| `cbmc`     | proof, for all inputs, of the checked arithmetic in `rt.h`                                                                 |
| `tsan`     | thread programs under ThreadSanitizer (also part of `tests/run.sh`)                                                        |
| `valgrind` | reads of uninitialised memory, which ASan and UBSan do not see                                                             |
| `coverage` | how much of each compiler file the test programs reach                                                                     |
| `afl`      | AFL++ feeds mutated sources to `check`                                                                                     |

`tools/safety.sh` alone runs `rc cbmc fuzz`; `tools/safety.sh all` runs everything. `FUZZ_N`, `FUZZ_SEED` and `AFL_SECONDS` set the effort.
None of this proves the compiler correct.

## Sources

- Zig allocators and DebugAllocator: <https://www.mintlify.com/ziglang/zig/stdlib/allocators>, <https://www.mintlify.com/ziglang/zig/api/heap> (third-party mirrors of the docs; check ziglang.org).
- Odin: <https://odin-lang.org/docs/faq>, <https://en.wikipedia.org/wiki/Odin_(programming_language)>.
- D: <https://dlang.org/spec/memory-safe-d.html>, <https://dlang.org/blog/?p=3095>, <https://dlang.org/blog/?p=3128>.
- Pony and ORCA: <https://www.doc.ic.ac.uk/~scd/ORCA_17.pdf>, <https://www.ponylang.io/media/papers/codesigning.pdf>.
- Objective-C ARC: Apple's "Transitioning to ARC Release Notes" and the Clang ARC specification (<https://rocm.docs.amd.com/projects/llvm-project/en/7.13.0-preview/LLVM/clang/html/AutomaticReferenceCounting.html>).
- Checked C: <https://github.com/checkedc/checkedc/wiki/New-pointer-and-array-types>, <https://github.com/Microsoft/checkedc/wiki/Bounds-safe-interfaces>.
- Cyclone: <https://www.cs.cornell.edu/projects/cyclone/online-manual/main-screen008.html>, <https://www.cs.cornell.edu/Projects/cyclone/online-manual/main-screen003.html>.
- Fil-C: <https://fil-c.org/invisicaps>, <https://lwn.net/Articles/1042938/>.
- V autofree: <https://docs.vlang.io/memory-management.html>.
- Miri: <https://rust.googlesource.com/miri/+show/HEAD/README.md>.
- Bacon and Rajan, *Concurrent Cycle Collection in Reference Counted Systems* (ECOOP 2001); Nim's `lib/system/orc.nim`; CPython's `InternalDocs/garbage_collector.md` (read earlier, see `CYCLES.md`).
