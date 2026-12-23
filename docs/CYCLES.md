# Reference cycles: what other languages do, and what texel does

Status: `weak[T]` and a cycle collector are implemented (2026-12-23). Nothing here is final.

## The problem

texel counts references to classes, strings, arrays and closures (see `DESIGN.md`). An object is
freed when its count reaches zero. If A holds B and B holds A, neither count reaches zero, so
both stay alive forever: a leak. Parent/child links, observers, caches that point back at their
owner, and closures stored in the object they capture are the usual ways to build one.
Tracing garbage collectors do not have this problem, which is why it is rarely discussed outside
languages that count references.

## What others do

Facts marked (verified) were read in a source or doc during this project; (memory) means written
from memory and worth re-checking before relying on it.

| Approach                                             | Languages                                                         | How cycles are handled                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
|------------------------------------------------------|-------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Tracing GC                                           | Java, Go, C#, JavaScript, Lua, Crystal (Boehm) (memory)           | Nothing special: unreachable cycles are found by scanning from the roots. Costs: pauses or write barriers, and compiled C has no map of its roots.                                                                                                                                                                                                                                                                                                                                                                                                                       |
| Counting + backup cycle collector                    | CPython; Nim `--mm:orc`                                           | Counting frees almost everything at once; a second algorithm finds the cycles. CPython runs a generational cycle detector over container objects (verified, CPython `InternalDocs/garbage_collector.md`). Nim ORC uses *trial deletion* from Bacon & Rajan 2001 with Lins' refinements (verified, `lib/system/orc.nim` header); Nim also ships `cyclebreaker.nim`, which breaks a cycle by setting one pointer to nil instead of collecting (verified).                                                                                                                  |
| Counting + weak references written by the programmer | Swift, Objective-C, Rust `Rc`/`Weak`, C++ `shared_ptr`/`weak_ptr` | You mark the back edge `weak`. Swift: a weak reference is always optional and reads as nil once the object is gone; `unowned` skips the check and traps (verified from several guides; the exact internals, side table versus a weak counter, were described inconsistently, so treat them as uncertain). Objective-C: `__weak` references are zeroed through a global weak table when the object dies (verified from objc4/libobjc2 docs). Rust: the box holds a strong and a weak counter; the value is dropped at strong 0 and the box is freed at weak 0 (verified). |
| Non-owning raw reference                             | Nim `{.cursor.}`                                                  | The field is simply not counted. Nim's docs say plainly this is not C++'s `weak_ptr`: it is a raw pointer with no check (verified, `doc/destructors.md`). Nim has no checked weak reference.                                                                                                                                                                                                                                                                                                                                                                             |
| Avoid cycles by construction                         | Koka (Perceus), Lean, Roc (memory for the last two)               | Data is immutable, so a value cannot point at something built after it. Koka's papers say Perceus cannot collect cycles and relies on limited use of mutable references (verified from search results). This is the opposite of texel's mutable-object style.                                                                                                                                                                                                                                                                                                            |
| Ownership instead of sharing                         | Rust (borrowing), Pony (reference capabilities, ORCA actor GC)    | A unique owner needs no count and cannot form a cycle by itself. Pony details: memory.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| Generation checks                                    | Vale                                                              | Each allocation slot has a generation number; a reference remembers the generation it expects and the check fails if the slot was reused. No counts, memory can be reused at once. Vale's own benchmark claims about 11% overhead for this versus about double for naive counting (claims from the Vale team, not measured here).                                                                                                                                                                                                                                        |
| Manual                                               | C, Zig, Odin                                                      | You free things; cycles are your problem.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |

## What texel does

**`weak[T]`**, the same model as Rust's `Rc`/`Weak` with Swift's reading rule:

- Every object has a strong count and a weak count. When the strong count hits zero the object's
  own references are released (its fields are dropped). The memory itself stays until the weak
  count is also zero, so a weak reference can safely ask "are you still alive?".
- `w.get()` returns `T?`: a new strong reference, or `NULL` if the object is gone. You cannot touch
  fields through a `weak[T]` without calling `get()` first, so a stale pointer is impossible.
- Cost: 4 more bytes per object, and a dead object's memory lingers while weak references to it
  exist (Rust has the same property).

```
class Node
  parent: weak[Node] = NULL      # the back edge does not keep the parent alive
  kids: array[Node] = []         # the forward edge does
```

**Where the leaks are: the leak report names them (2026-12-22).** `-D TX_LEAKCHECK` (compiled and interpreted) now prints, after the count, the
places that allocated the objects still alive at exit, most first:

```
texel: leak: 2 object(s) never released
  1 allocated at leak_report.texel:13
  1 allocated at leak_report.texel:14
```

A leak shows up as a few allocation sites whose objects never go away; `tests/texelc/leak_report.texel` is the smallest example (it hands two references to a raw pointer, which no collector can take back; it used to be a cycle). First real
measurement (2026-12-22): **the compiler itself** (the biggest texel program, about 20,000 lines) leaked about 1,150 objects per run on its own
source. valgrind sees it as one "definitely lost" block with the rest hanging off it; nobody had run a leak tool on the compiler until then. The sites
(`check.texel`'s `array[Field]`, `ir.texel`'s `Ty`) are its type graph: a recursive type refers to itself (`Node.kids: array[Node]`), so the graph is a
cycle, and nothing broke it. That was the reason to build the collector below instead of waiting for a program to need it.

### The cycle collector (built 2026-12-23)

Reference counting frees everything that is not in a cycle at once, as before. On top of it runs **synchronous trial deletion** (Bacon and Rajan 2001,
the algorithm of Nim's ORC), so *safe code no longer leaks*: two objects that point at each other are freed once nothing else reaches them, and their
`drop` methods run. `weak[T]` stays: it says what you mean, frees sooner, and costs nothing at collection time.

How it works, short:
1. **Which types can be on a cycle** is decided at compile time (`selfhost/cycles.texel`, shared by the C backend and the interpreter). A graph of
   "what can hold a counted reference to what": a class holds what its fields hold, plus every subtype of it (a field of type `Shape` may hold a
   `Circle`); an array holds its element type; every closure holds what any lambda captures. A type that can reach itself is *cyclic*. A program with no
   recursive type (strings, plain classes, arrays of numbers) pays nothing: its releases are the old `tx_release_`.
2. **Candidates.** Releasing a value of a cyclic type with `tx_release_c_`, when the count does not reach zero, puts the object on a per-thread candidate
   list (a flag bit in the object, and its place in the list, `ci`, in the header: 24 bytes now, 8 more than before). An object that dies while on the
   list is taken off it again at once, in constant time, and freed. (Searching the list for it instead made a program that builds and frees trees three
   times slower: the object is rarely near the end.)
3. **A collection** starts when the list is long enough. It *subtracts* every reference that comes from inside the graph the candidates reach (mark gray),
   gives them back for everything that still has a reference from outside (scan, black), and what is left (white) can only be reached from itself: it is
   dropped and freed. The graph is walked with explicit stacks, so a list of a million links does not overflow the C stack.
4. **No type table.** Each generated `drop` function of a cyclic type has a second mode: when `tx_trace` is set it calls it on every counted field and
   returns, instead of releasing them. The interpreter does the same from its type tables, and both follow the same rules at the same points, so a
   compiled, a jitted and an interpreted program free the same objects (the `drop` calls come out in the same order too).
5. **When.** After a collection the next one waits for half as many candidates as the last one walked nodes (at least 1,024), and twice as long as
   the last time when it found almost no garbage (a program whose cycles are alive, like a syntax tree), up to 4 million. `collect_cycles()` runs one now
   and returns how many objects it freed; `-D TX_LEAKCHECK` runs one at exit, because a cycle nobody can reach is not a leak the program could have avoided.

What to know:
- **A `drop` method of an object in a cycle must not touch other objects of the same cycle.** They may have been dropped already (a field they held may
  be gone). Close your own file, free your own handle; do not read your neighbour. (Java finalizers, Python before 3.4 and Nim's destructors have the
  same rule.) When the collector runs is not defined, only that it runs before the program ends under `TX_LEAKCHECK`, so never rely on a `drop` of a
  cyclic object for something with a deadline.
- **Not traced**: references through an `own[T]` and through `weak[T]` (a weak reference is not a reason to keep anything). A cycle that closes only
  through an `own[T]` field is not found.
- **What it costs** (measured 2026-12-23, `-O 2`, one machine). Programs with no cyclic type: no collector work, but every object has an 8-byte bigger
  header (`ci`). A program whose live data is one big cyclic graph is a bad case, and the compiler is exactly that: compiling `selfhost/check.texel`
  takes 0.62 s instead of 0.54 s (+15%) because each collection walks the whole live syntax tree and the type graph; most of the 1.9 million candidates
  are live objects that were released once. A program that builds and frees many small trees (`bench/programs/binary_trees`, depth 16) takes 0.54 s
  instead of 0.46 s (+17%): it was 1.45 s (+230%) while a dying object was searched for in the candidate list instead of knowing its place. With
  `--no-cycles` the collector is off (no candidates, no collections; the header is still 24 bytes) and the old leaks come back. Where it can be made cheaper is listed under "Ideas" below.
- **The compiler leaks nothing now**: `tests/compiler_leaks.sh` builds it with the leak check and requires 0 objects alive at exit on three inputs
  (was 1,152 on `selfhost/check.texel`).

**Also planned, separately:** `own T` (unique owner, no count, cannot form cycles) and an
`unmanaged` raw reference for hot loops (like Nim's `cursor`, unchecked, inside `unsafe`).

## Ideas to evaluate later

- **A compile-time warning** when a class's fields can reach the same class strongly through a
  path other than a plain `T?` chain (`Node.kids -> array[Node]` with a strong `parent`). Linked
  lists would be noise, so it needs a rule that tells them apart.
- **Vale-style generation checks** as an alternative implementation of `weak[T]` that frees
  memory immediately. It needs slot-reusing allocation, so it is a bigger change than the counts.
- **Checked `unowned`** (Swift): a reference that is not counted but traps if the object is gone,
  for the very common case where the child can never outlive the parent.
- **Leak report at exit**: `-DTX_LEAKCHECK` already reports leaked objects; naming the cycle's
  types in that report would point at the missing `weak`.
- **A cheaper collection** for programs with a big live cyclic graph: the walk takes three passes over every candidate's subgraph and is memory-bound
  (about 0.2 us per node on the test machine). Candidates are the objects released once and then kept; skipping an object that was retained again since
  it was buffered (Bacon and Rajan's "purple" state), or collecting only objects allocated since the last collection (CPython's young generation),
  would walk less. Not done: measure on real programs first.

## Sources

- Bacon & Rajan, *Concurrent Cycle Collection in Reference Counted Systems*, ECOOP 2001.
- Nim: `lib/system/orc.nim`, `lib/system/cyclebreaker.nim`, `doc/mm.md`, `doc/destructors.md`
  (in the Nim repository).
- CPython `InternalDocs/garbage_collector.md`.
- Swift, *Automatic Reference Counting*; Apple objc4 `objc-weak.h`; GNUstep libobjc2 weak references.
- Reinking et al., *Perceus: Garbage Free Reference Counting with Reuse* (Koka).
- Vale: generational references (vale.dev/blog/generational-references).
