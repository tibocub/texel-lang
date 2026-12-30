# Pooled types: design

Agreed 2026-12-28. Built and on `main`: `pool struct`, `Pool[N].new()`, `add`, `remove`, `len`, `items()`,
`.alive`, the checks on stale handles and the wrong pool. Handles are still the 16-byte pair.

A `ref` parameter given a field of a node gets a copy; a `var` one (or a `var self` method) is a compile error, since the
node may be removed during the call. `for n in pool` walks the nodes there were when the loop
started. Top-level pools are not supported.

## Decisions
- A type opts in with `pool struct`. `Node` then always means a handle; reading a field through it looks like a class.
- Every node comes from a pool the program names (`var nodes = Pool[Node].new()`). There is no hidden global pool, because
  nothing would ever free what went into it.
- A handle points at its slot and carries a generation number (as in Vale's generational references), so any number of pools
  of a type work, and following a link needs no pool. Removing a node changes the slot's generation: a later use stops the
  program.
- A pool owns its nodes: when it goes away they are all removed. This stands in for regions, checked when run.

## Sketch
```
pool struct Node
  val: int = 0
  next: Node?                    # empty until set

fn main()
  var nodes = Pool[Node].new()
  let a = nodes.add(val: 1)
  let b = nodes.add(val: 2, next: a)
  print(b.next.val)
  for n in nodes                 # every live node
    print(n.val)
  nodes.remove(a)
  if b.next.alive
    print(b.next.val)
  print(a.val)                   # stops: use of a removed Node
```

## Rules
- A handle is not reference-counted; cycles of pooled nodes need no collector.
- A `str`, array or class inside a node is counted, and released when the node is removed.
- Removing twice, or through the wrong pool, stops the program.
- Slot memory stays with its type: it is reused for more of the same type, never for anything else, so an old handle can
  always read its generation.

## Representation
- 64-bit targets: slot address in the low 48 bits, generation in the high 16. A slot is retired after 65,535 reuses.
  Where high address bits are taken (Android tags heap pointers, 5-level paging), use the 16-byte pair.
- 32-bit and wasm: pointer plus 32-bit generation, 8 bytes.

## Still to solve
- A function holding a `ref` into a node that gets removed: the compiler must keep what it reads alive (the same fault as
  was fixed for arrays).
- The interpreter and the JIT need pools from the start.
- Threads: a pool is handed over whole with `move` (see `CONCURRENCY.md`); sharing one that changes is a data race.

## Measured (throwaway C, 2026-12-28, best of 7, other programs running)
Time against passing a pool and a plain index (1.00), gcc and clang at -O2:

|                       | one pool per type | pointer + generation, 16 B | the same in 8 B | raw pointers |
|-----------------------|-------------------|----------------------------|-----------------|--------------|
| tree in cache         | 0.88-1.02         | 0.84-0.92                  | 0.81-0.83       | 0.73-0.83    |
| 1M-node tree          | 0.90-1.02         | 1.14-1.17                  | 0.88-0.91       | 0.83-0.87    |
| shuffled chain        | 1.00              | 0.99-1.00                  | 1.00-1.02       | 0.95-0.98    |
| entities with removal | 0.96-1.00         | 1.14-1.39                  | 0.82-0.97       | 0.70-0.76    |

A handle that carried a pointer to its pool cost up to 1.5 times the time and 1.5 times the memory, so it was dropped.
Slot retirement was not in the test, and nothing was compared with today's classes or run under the JIT.

## Pools against classes (2026-12-28, best of 3, one machine with other programs running)
`tree` builds and walks 32k-node trees; `ent` updates 10,000 entities and replaces 200 a round.

| Seconds     | compiled -O2 | `--jit` | `--interp` (1/20 the work) |
|-------------|--------------|---------|----------------------------|
| tree, class | 0.50         | 1.14    | 4.5                        |
| tree, pool  | 0.34         | 1.58    | 37.3                       |
| ent, class  | 0.38         | 2.51    | 1.4                        |
| ent, pool   | 0.28         | 3.51    | 7.3                        |

Memory was about the same. Compiled, pools are 1.4 times as fast; under TinyCC 1.4 times as slow, and in the interpreter 5 to
8 times. Likely cause, not profiled: every field read through a handle calls `_at()`, which neither of those inlines.
