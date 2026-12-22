# Reference cycles: what other languages do, and what texel does

Status: `weak[T]` is implemented. A cycle collector is not. Nothing here is final.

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

A cycle shows up as a few allocation sites whose objects never go away; `tests/texelc/leak_report.texel` is the smallest example. First real
measurement: **the compiler itself** (the biggest texel program, about 20,000 lines) leaks about 1,150 objects per run on its own source, and the sites
(`check.texel`'s `array[Field]`, `ir.texel`'s `Ty`) are its type graph: a recursive type refers to itself (`Node.kids: array[Node]`), so the
graph is a cycle, and nothing breaks it. For a compiler that runs for a second this costs nothing; it is a fair sign that real programs
(trees with parent links, graphs, caches) will build cycles without anyone choosing to. Not all of the report is cycles: objects held by a global
when the program calls `exit()` also count, so read the sites before blaming a cycle.

**Not built, and why it might be**: a Nim-style trial-deletion cycle collector in the shared
runtime. It would make `weak[T]` unnecessary for correctness (only for intent) at the price of
extra header bits and a traversal function per class. We will wait to see whether weak references
are enough in real code before paying for it. (The measurement above is the first data: a cycle that nobody wrote on purpose.)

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

## Sources

- Bacon & Rajan, *Concurrent Cycle Collection in Reference Counted Systems*, ECOOP 2001.
- Nim: `lib/system/orc.nim`, `lib/system/cyclebreaker.nim`, `doc/mm.md`, `doc/destructors.md`
  (in the Nim repository).
- CPython `InternalDocs/garbage_collector.md`.
- Swift, *Automatic Reference Counting*; Apple objc4 `objc-weak.h`; GNUstep libobjc2 weak references.
- Reinking et al., *Perceus: Garbage Free Reference Counting with Reuse* (Koka).
- Vale: generational references (vale.dev/blog/generational-references).
