# Memory: what was agreed, and the order to build it (2026-12-28)

Steps 1 to 3 of the order of work are built (pool handles are still 16 bytes, not 8). `MEMORY_MODEL.md` is the study that came before; where they differ, this file holds.

## The levels
1. **Counted, with a cycle collector** (today): classes, arrays, `str`. Files, sockets and child processes close themselves.
2. **Pooled types** (`POOLS.md`): `pool struct`, named pools, handles checked by generation.
3. **Values and borrows** (today): structs, `ref` and `var` parameters, and inline arrays and strings (`T[N]`, `T[..N]`,
   `str[..N]`), which live inside the value and allocate nothing (`GOOSE_REVIEW.md`; `flat struct` saves such values as bytes).
4. **`unsafe`** (today): raw pointers and C resources, now with a warning when one is forgotten.

For threads: copy by default, `move` and `freeze` (`CONCURRENCY.md`).

## The warnings

**1. Never freed.** `alloc` memory, and what a C function returns that must be given back, warn when the function can end without it being freed:

```
unsafe
  let p = alloc(int, 4)                    # warning: `p` is never freed [not-freed]

import c "stdio.h" as io
  fn fopen(path, mode) closed by fclose    # under the import, next to the call shapes
```

Quiet when it is freed (`free`, `defer`), returned, stored, or passed to a function: fewer false alarms, at the price of missing a
function that only reads it. The common libc pairs are known to the checker.

**2. Write errors lost.** A file that was written to and is dropped without `close` still closes, but a failure at that last step
goes unreported:

```
let f = fs.open("save.dat", "w")?
f.write(data)?                             # warning: call `f.close()?` to see whether the write succeeded
```

Both cost nothing when the program runs.

## Order of work
1. The `not-freed` warning for `alloc` (checker only).
2. `closed by` under an import, and the libc pairs in std; then the lost-write-error warning for files.
3. Pools: checker and C backend, then interpreter and JIT, then the `ref`-into-a-removed-node case (`POOLS.md`).
4. `move(x)`.
5. `freeze(x)`, after measuring what thread-safe counts cost.

Before 3: the test runner in Texel, so that a change this large is quicker to check.

## Still open
- The grow-only array of `MEMORY_MODEL.md`: pools may cover what it was for. Decide after pools are in use.
- The compiler optimisations listed in `ROADMAP.md` are on hold until the language is more settled.
