# Regions: Goose's memory management as a third option in texel

Status: proposal. Nothing here is built. Goose was studied from its specification (`docs/goose_spec.md`) and probed with a compiler built
from commit `6a4acbf2` (2026-12-26).

## 1. What Goose does

No heap, no collector, no `free`. Every dynamic value belongs to a variable and lives on one of a few **data stacks**: large reservations
of address space where growing is a pointer bump and nothing ever moves. Leaving a scope resets the top.

| Idea                  | What it gives                                                                                               | Section |
|-----------------------|-------------------------------------------------------------------------------------------------------------|---------|
| One stack per live growable value | a push never moves elements, so a reference taken early stays valid                             | 1.3     |
| Roots                 | the compiler records which variable each reference points into; no lifetime annotations                     | 9.2     |
| Outlives rule         | a reference cannot be returned or stored past its root                                                      | 9.1     |
| Shrink rule           | `pop` and `clear` compile only where nothing live can point into the array                                  | 5.1     |
| Grow-shrink arrays    | pop at any time, but references into them may only sit in local variables                                   | 5.2     |
| Slot and slice pools  | for lifetimes that do not nest; a stale reference reads another value of the same type, never bad memory    | 5.4     |
| Flat inline values    | strings and arrays stored inside their parent, no pointer per element                                       | 3.3, 3.4 |
| Relative references   | links as 1 to 8 byte offsets; a whole structure can be saved or mapped as bytes                             | 3.9     |

Measured with the built compiler:

| Program                                                        | Result                                           |
|----------------------------------------------------------------|--------------------------------------------------|
| return a reference to a local                                  | rejected                                         |
| store a reference to an inner variable in an outer one         | rejected                                         |
| `clear` while a reference is used later                        | rejected                                         |
| `clear` while another array holds a reference into it          | rejected, and names the line that stored it      |
| `pick(a, b, true)` returns into `a`, then `b.clear()`          | rejected although safe: both arguments are roots |
| free a pool slot, allocate, read through the old reference     | accepted, prints the new value                   |
| recursion holding a growable local across the call             | rejected                                         |
| index into an array of strings                                 | rejected: variable-size elements are walked      |
| assign a longer string to a stored string field                | rejected: frozen at construction                 |

## 2. What it costs

- **A way of thinking.** The programmer decides who owns data and for how long. Goose's own list of limits: no escaping closures, no
  function pointers, no dynamic dispatch beyond enum tags, whole-program compilation only.
- **Checker size.** Its type checker is about 27,700 lines of C++; `selfhost/check.texel` is about 6,000. Much of it serves variable-size
  inline values, relative references and per-root specialization.
- **Address space.** It reserves 2 GB per stack and relies on the OS to commit pages on use. That is not ISO C.
- Its speed figures (about 1.2x over hand-written C++) are its own benchmarks; not reproduced here.

## 3. Proposal: take the core, not the whole language

Three ways to write the same program, mixable function by function:

| Level    | Data is                                      | Freed            | Safety                        |
|----------|----------------------------------------------|------------------|-------------------------------|
| counted  | `class`, `array`, `str`, closures (today)    | automatically    | run time                      |
| regions  | region arrays, references and views into them | at end of scope | compile time                  |
| unsafe   | `alloc`, `T*`, `Arena` (today)               | by hand          | yours, `--safe` helps         |

```
struct Node
  value: int
  next: Node?

fn build(out: Node[>..]&, n: int): Node?
  var head: Node? = NULL
  for i in 0..n
    let node .= out.push(Node(value: i, next: head))    # never moves, stays valid
    head .= node
  return head

fn main()
  var nodes: Node[>..] = []                             # released when main ends
  var h .= build(nodes, 3)
  while h
    print("#{h.value}")
    h .= h.next
```

The spelling is Goose's where texel allows it (section 6).

**Rules that keep the two safe worlds apart**

1. A region element is plain data: numbers, `bool`, enums, structs of these, and references or views into regions. No `class`, `array`,
   `str` or closure. Regions therefore need no destructors and no counts.
2. A region reference or view lives only in locals, parameters, results and other region elements. It is never stored in a class, an array,
   a global, a closure, or sent to a thread. Otherwise counted data, which lives arbitrarily long, could outlive the region.
3. Counted code may hold a whole region only as a local variable, and pass it down.
4. A function called through a value or an interface may read through a region reference but not keep it. Texel has both kinds of call,
   which Goose does not.

**How the checker can be smaller than Goose's.** Goose re-checks each function for every combination of roots it is called with. Instead,
compute one summary per function: which parameters the result can point into, and which parameter is stored into which. Callers apply
the summary. No code is duplicated, at the price of some precision, which section 1 shows Goose also gives up in places.

**Memory without leaving ISO C.** The checks happen in the compiler and ask nothing of C. The storage is a typed array per region
(`Node *data`), so no byte buffer is reinterpreted and no behaviour is undefined. Growing without moving has three choices:

| Storage                                             | ISO C        | Limit          | Cost                                                  |
|-----------------------------------------------------|--------------|----------------|-------------------------------------------------------|
| one block, capacity given (`malloc`, abort if full) | yes, C89     | fixed          | none                                                  |
| chain of blocks, each twice the last                | yes, C89     | memory         | indexing finds the block; a view cannot cross blocks  |
| reserved address space (`mmap`, `VirtualAlloc`)     | no, per OS   | very large     | a platform layer                                      |

Proposed: the first for stage 1, then the third behind a platform layer (as `TX_TLS` does for thread-local storage) with the first as
the fallback. The second is for targets that have no virtual memory and cannot fix a capacity.

## 4. Stages

| # | Adds                                                                                | Why this order                              |
|---|-------------------------------------------------------------------------------------|---------------------------------------------|
| 1 | grow-only `region[T]` of plain data, references that cannot escape their function    | already replaces most unsafe `Arena` use    |
| 2 | views (`view[u8]`), results that borrow from parameters, references inside elements  | strings, parsers, linked structures         |
| 3 | `clear` and `pop` under the shrink rule                                              | reusable scratch buffers, stacks            |
| 4 | `Pool[T]` with generation-checked handles                                            | lifetimes that do not nest                  |
| 5 | maybe: inline variable-size elements, relative references, serialization             | the most checker work for the fewest users  |

Stage 4 departs from Goose on purpose: a stale handle aborts instead of reading the new occupant (`MEMORY_SAFETY.md`, section 3).

**Testing.** A borrow rule that is wrong in one case is worse than `unsafe`, because people trust it. Goose's `test/errors` (120 files)
and `test/lifetimes` list the programs that must be rejected; port the relevant ones before writing each rule (Apache 2.0, keep the
notice). Every accepted test also runs under `--safe`, whose sanitizer sees what the checker missed.

**Before stage 1:** write a JSON parser and a game entity list by hand in the proposed syntax. If they read badly, change the design
while it is free.

## 5. To decide

1. Core subset (stages 1 to 4), or all of Goose's model including inline variable-size values? Recommended: core.
2. Pools: abort on a stale handle (recommended), or Goose's read of the new value?
3. The three choices at the end of section 6.

## 6. Goose's syntax in texel

Each form was fed to `build/texelc` (2026-12-26).

**Free today (an error now), so it can be taken as it is**

| Form | Meaning | Parser work |
|---|---|---|
| `T[>..]` `T[>..<]` `T[..k]` `T[..]` `T[]` `T[k]` `T[:]` | the array family (texel has no fixed-array syntax today) | accept them in the brackets, and repeated: `u8[][>..]` |
| `T&` `T&<u32>` `T&<u32 in pool>` | references | a suffix like `*`, with no space before it |
| `T?` on a struct or a scalar | optional reference (today: "only classes can be nullable") | none |
| `r .= x`, `let r .= x`, `a .== b`, `a .!= b` | rebind, identity | three operators |
| `a[^1]`, `[v; n]`, `[..cap]` | from the end, fill, empty limited array | expression forms |
| `const T&`, `root struct`, `recursive fn`, `return x from f` | | `root`, `recursive` and `from` stay usable as names |

**Already taken, so something has to give**

| Goose | Texel today | Resolution |
|---|---|---|
| `T[u8]`: length stored as `u8` | `Name[u8]` is a generic type's argument | no new syntax: the checker reads it by what `Name` is. A generic type always needs arguments, so there is no overlap |
| `x as T&` | `x as u8&3` is `(x as u8) & 3` | no `&` directly after `as` or `is` |
| `T&=` | `&=` is one token | split it in a type |
| `let r = &x` infers a reference | in `unsafe` it is a pointer `T*` | pointer in `unsafe` unless the declared type is `T&`; reference outside (an error today) |
| `X { a: 1 }` | `X(a: 1)`; `{` opens a block | keep texel's: `if a == X {` would be ambiguous |
| `fn f<T>()` | `fn f[T]()` | keep texel's |
| `-> T` | `: T` | keep texel's |
| `null`, `as!`, `//` | `NULL`, `as%`, `#` | keep texel's |

Braces and `;` need no change: both already work. `copy(x)` can be a built-in, as `box` is.

**Same characters, different behaviour.** These matter more than the parser.

- `r = v` writes through a reference in Goose. A texel class variable or pointer is re-pointed by `=`. So `h = h.next` would quietly copy a
  node over another. Proposed: when the right side is itself a reference, `=` is an error, and the programmer writes `.=` (re-point) or
  `copy(...)` (write through). This is stricter than Goose.
- `T?` means a nullable counted object for a class and a borrowed reference for anything else. `age: int?` does not hold an optional number.
  `Option[int]` still does.
- `==` on references compares what they point at; on class values it compares identity, as now.

**Three choices**

1. Parameters: texel's `ref p: T` and `var p: T` already lend a value. Keep them for parameters and use `T&` for what is stored or
   returned (recommended), or also accept `p: T&`.
2. Views: `T[:]` and today's `slice[T]` (which keeps its `array` alive by counting) look alike. Recommended: both spellings, two types.
3. Lengths: `usize` as for `array` (recommended, one rule), or Goose's signed `.len`.

## 7. From Goose's ownership note

`docs/design/ownership.md` separates an **obligation** (checked: hand this handle back exactly once) from a **release** (code the compiler
inserts). Goose built only the first, as `linear`, and lists as its biggest gap that any code can write a pool's fields. Texel already has
that guard for types holding pointers (`pointer-field`), and `own[T]` has the release half.
