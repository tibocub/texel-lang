# Benchmarks, and where the time goes

Why these exist: to know what things cost and to notice early when a design choice is taking texel in the wrong direction. They are not
there to win comparisons, and nothing here was tuned for. Rule while the language is young: **measure, understand, write it down; don't
optimize yet** (the one exception, below, was a quadratic bug, not tuning).

## The programs

`bench/programs/` has 13 programs, each written the way a programmer of that language would write it (no tricks) in **texel, C, Nim and
Lua** (the Lua files run on Lua 5.4 and LuaJIT). Each takes its size as the first argument and prints a checksum; `bench/run.py` refuses a
result unless every implementation prints exactly what the C one prints.

| program | what it exercises |
|---|---|
| fib | function calls (with a global call counter, see "Pitfalls") |
| collatz | 64-bit integer arithmetic and branches |
| sieve | a big array of bools, strided writes |
| matmul | float arrays, three nested loops, index arithmetic |
| nbody | structs in an array, float math, `sqrt` (Benchmarks Game) |
| mandelbrot | tight float loops with an early exit |
| fannkuch | small integer arrays, many swaps (Benchmarks Game) |
| sort | a hand-written quicksort (the language, not the library) |
| binary_trees | allocating and freeing millions of small objects |
| hashmap | insert and update with integer keys |
| strings | build a long text with a builder, then scan its bytes |
| lexer | scan a long source text byte by byte, classify tokens |
| dispatch | a method call through an interface over mixed objects |

## How to run

```
python3 bench/run.py                      # native sizes: c, nim, texel (-O2), texel-jit, luajit, lua
python3 bench/run.py --small              # sizes the interpreter can finish; adds texel-interp
python3 bench/run.py --only fib,sort --impls c,texel
python3 bench/run.py --resume --write     # reuse saved measurements of a stopped run; append the tables to bench/results.md
```

Times are wall-clock, best of 2, for the whole process. For `texel-jit` and `texel-interp` that includes start-up (the interpreter 0 s, the
jit about 0.03 s to compile). Compared: C is `gcc -std=c11 -O2`; Nim is `-d:release` (overflow and bounds checks stay on, as texel's do);
texel is `texelc build -O 2`. Machine: Intel i5-3320M (2 cores, 4 threads, 2012), gcc 16.2, Nim 2.2.10, Lua 5.4.8, LuaJIT 2.1.

## Results

### Compiled and jitted code (native sizes: C takes 0.2 to 0.4 s)

| program | c s | nim s | texel s | texel-jit s | luajit s | lua s | nim/c | texel/c | texel-jit/c | luajit/c | lua/c |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| fib (n=40) | 0.29 | 0.59 | 0.74 | 3.86 | 3.27 | 20.60 | 2.0x | 2.5x | 13.3x | 11.3x | 71.0x |
| collatz (n=1000000) | 0.19 | 0.35 | 0.31 | 4.81 | 0.70 | 8.10 | 1.9x | 1.6x | 25.9x | 3.8x | 43.5x |
| sieve (n=20000000) | 0.33 | 0.39 | 0.38 | 1.17 | 0.78 | 3.30 | 1.2x | 1.1x | 3.6x | 2.4x | 10.0x |
| matmul (n=500) | 0.23 | 0.53 | 0.73 | 5.57 | 0.73 | 5.48 | 2.3x | 3.2x | 24.1x | 3.1x | 23.7x |
| nbody (n=3000000) | 0.33 | 0.39 | 0.40 | 5.44 | 0.96 | 16.05 | 1.2x | 1.2x | 16.7x | 2.9x | 49.4x |
| mandelbrot (n=2000) | 0.39 | 0.41 | 0.41 | 0.90 | 0.44 | 12.33 | 1.0x | 1.0x | 2.3x | 1.1x | 31.6x |
| fannkuch (n=10) | 0.22 | 0.32 | 0.25 | 3.57 | 0.62 | 4.73 | 1.5x | 1.2x | 16.5x | 2.9x | 21.9x |
| sort (n=3000000) | 0.28 | 0.37 | 0.34 | 2.04 | 0.75 | 3.18 | 1.3x | 1.2x | 7.3x | 2.7x | 11.3x |
| binary_trees (n=16) | 0.40 | 0.20 | 0.51 | 0.95 | 0.67 | 2.29 | 0.5x | 1.3x | 2.4x | 1.7x | 5.8x |
| hashmap (n=3000000) | 0.32 | 0.59 | 0.77 | 1.92 | 0.52 | 1.11 | 1.8x | 2.4x | 5.9x | 1.6x | 3.4x |
| strings (n=3000000) | 0.25 | 0.22 | 0.46 | 1.53 | 0.36 | 4.21 | 0.9x | 1.9x | 6.2x | 1.4x | 17.0x |
| lexer (n=1000000) | 0.30 | 0.37 | 0.77 | 7.35 | 1.34 | 19.54 | 1.2x | 2.6x | 24.5x | 4.5x | 65.2x |
| dispatch (n=50000) | 0.15 | 0.31 | 0.22 | 1.09 | 1.01 | 3.60 | 2.0x | 1.5x | 7.2x | 6.7x | 23.8x |

Peak memory in MB:

| program | c MB | nim MB | texel MB | texel-jit MB | luajit MB | lua MB |
|---|---:|---:|---:|---:|---:|---:|
| fib | 2 | 2 | 2 | 7 | 3 | 3 |
| collatz | 2 | 2 | 2 | 7 | 3 | 3 |
| sieve | 21 | 21 | 21 | 26 | 259 | 515 |
| matmul | 8 | 8 | 8 | 13 | 9 | 15 |
| nbody | 2 | 2 | 2 | 64 | 3 | 3 |
| mandelbrot | 2 | 2 | 2 | 7 | 3 | 3 |
| fannkuch | 2 | 2 | 2 | 7 | 3 | 3 |
| sort | 14 | 25 | 14 | 19 | 35 | 67 |
| binary_trees | 6 | 6 | 8 | 12 | 38 | 25 |
| hashmap | 66 | 194 | 62 | 66 | 59 | 75 |
| strings | 24 | 79 | 46 | 51 | 110 | 344 |
| lexer | 96 | 95 | 189 | 194 | 190 | 190 |
| dispatch | 2 | 2 | 2 | 7 | 3 | 3 |

### The interpreter (small sizes, so it finishes)

| program | c s | nim s | texel s | texel-jit s | texel-interp s | luajit s | lua s | nim/c | texel/c | texel-jit/c | texel-interp/c | luajit/c | lua/c |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| fib (n=30) | 0.01 | 0.01 | 0.01 | 0.07 | 5.71 | 0.04 | 0.16 | 1.4x | 1.6x | 12.2x | 972.8x | 6.5x | 27.8x |
| collatz (n=60000) | 0.02 | 0.02 | 0.02 | 0.26 | 4.05 | 0.04 | 0.38 | 1.6x | 1.5x | 17.0x | 262.1x | 2.8x | 24.4x |
| sieve (n=1000000) | 0.01 | 0.01 | 0.01 | 0.10 | 2.41 | 0.04 | 0.12 | 1.4x | 1.3x | 11.7x | 291.6x | 4.2x | 14.1x |
| matmul (n=100) | 0.00 | 0.01 | 0.01 | 0.08 | 1.40 | 0.01 | 0.05 | 2.0x | 1.7x | 18.7x | 335.8x | 2.5x | 11.8x |
| nbody (n=40000) | 0.01 | 0.01 | 0.01 | 0.18 | 10.61 | 0.02 | 0.22 | 0.8x | 0.9x | 17.7x | 1025.4x | 2.2x | 21.5x |
| mandelbrot (n=300) | 0.01 | 0.01 | 0.01 | 0.06 | 3.87 | 0.02 | 0.29 | 1.0x | 1.0x | 5.0x | 305.8x | 1.3x | 22.6x |
| fannkuch (n=9) | 0.02 | 0.03 | 0.03 | 0.35 | 15.99 | 0.07 | 0.45 | 1.4x | 1.1x | 14.8x | 665.2x | 2.7x | 18.5x |
| sort (n=150000) | 0.02 | 0.02 | 0.02 | 0.13 | 3.72 | 0.05 | 0.14 | 1.1x | 1.1x | 7.9x | 224.8x | 2.9x | 8.7x |
| binary_trees (n=12) | 0.03 | 0.02 | 0.03 | 0.09 | 1.85 | 0.04 | 0.10 | 0.6x | 1.1x | 3.6x | 71.8x | 1.5x | 4.0x |
| hashmap (n=100000) | 0.01 | 0.02 | 0.01 | 0.09 | 5.01 | 0.02 | 0.03 | 2.0x | 1.3x | 8.4x | 446.4x | 1.5x | 2.4x |
| strings (n=100000) | 0.01 | 0.01 | 0.02 | 0.09 | 2.40 | 0.02 | 0.11 | 0.8x | 1.3x | 6.5x | 177.6x | 1.1x | 8.4x |
| lexer (n=10000) | 0.01 | 0.01 | 0.01 | 0.12 | 6.41 | 0.02 | 0.20 | 0.9x | 1.4x | 13.8x | 732.4x | 2.6x | 23.2x |
| dispatch (n=1000) | 0.01 | 0.01 | 0.01 | 0.06 | 3.54 | 0.03 | 0.08 | 1.7x | 1.1x | 8.8x | 488.3x | 3.8x | 11.3x |

Peak memory in MB:

| program | c MB | nim MB | texel MB | texel-jit MB | texel-interp MB | luajit MB | lua MB |
|---|---:|---:|---:|---:|---:|---:|---:|
| fib | 2 | 2 | 2 | 7 | 5 | 3 | 3 |
| collatz | 2 | 2 | 2 | 7 | 5 | 3 | 3 |
| sieve | 3 | 3 | 3 | 8 | 7 | 11 | 19 |
| matmul | 2 | 2 | 3 | 7 | 6 | 3 | 4 |
| nbody | 2 | 2 | 2 | 64 | 61 | 3 | 3 |
| mandelbrot | 2 | 2 | 2 | 7 | 5 | 3 | 3 |
| fannkuch | 2 | 2 | 2 | 7 | 5 | 3 | 3 |
| sort | 3 | 3 | 3 | 8 | 6 | 5 | 7 |
| binary_trees | 2 | 3 | 2 | 7 | 6 | 5 | 4 |
| hashmap | 4 | 8 | 3 | 8 | 7 | 5 | 5 |
| strings | 3 | 4 | 3 | 8 | 8 | 6 | 14 |
| lexer | 3 | 3 | 4 | 9 | 8 | 5 | 4 |
| dispatch | 2 | 2 | 2 | 7 | 5 | 3 | 3 |

(`nbody` uses 64 MB under the jit and the interpreter because `import std/math` makes the compiler read `<math.h>` through libclang in the
same process; the compiled program does not carry it.)

## What this says

**Compiled texel** is within 1.0x to 1.6x of C on eight of the 13 programs, 1.9x to 3.2x on the other five (matmul, lexer, fib, hashmap, strings), and about level with Nim. The costs, from the biggest down:

| cost | where it shows | what it is |
|---|---|---|
| checked arithmetic and bounds checks | matmul 3.2x, fib 2.5x | every `+ - *` and every `a[i]` has a branch; C has none, Nim (`-d:release`) has them too (matmul 2.3x) |
| reference counting + `malloc` | binary_trees: 66% of the time is `malloc`/`free`/`tx_release_` | Nim's allocator is 2x faster than glibc's here, so texel is 2.5x behind Nim on this one |
| a retain/release pair around `self.field.method()` | lexer 2.6x, strings 1.9x, StringBuilder everywhere | `self.bytes.push(x)` compiles to `retain(self->bytes); push; release(...)`: one pair per call (found with `--stats`: 1.96M retains for 1.96M bytes). Not fixed |
| `Map` written in texel | hashmap 2.4x (Nim 1.8x) | probing and `Option` results in texel code, no native table |
| nothing | mandelbrot 1.0x, sieve 1.1x, nbody 1.2x, sort 1.2x, fannkuch 1.2x | straight loops over C values compile to what C compiles |

**The jit (TinyCC)** is 2.3x to 26x slower than `gcc -O2` (mostly 6x to 25x), about what `gcc -O0` gives: TinyCC does not optimise. Against
Lua 5.4 it is 1.3x to 14x faster on eleven programs, level on matmul and 1.7x slower on hashmap. **LuaJIT is faster than texel's jit on
every program**, by 1.1x (fib, dispatch) to 7.6x (matmul). Its win is start-up: 0.03 s against 0.16 s to 0.6 s for gcc, which is why it is
the tier for interactive work.

**The interpreter** is **about 70x to 1000x slower than C** (C's small-size times are 0.01 s apart, so those ratios are rough) **and 11x to 167x
slower than Lua 5.4, typically 20x to 45x**. That is not decent for running a big project interpreted. It is a tree walker over the IR that handles every value as an untagged machine word in C's layout, so the types are not the
reason; the evaluation strategy is. `hashmap` is the worst (170x behind Lua) because the `Map` is itself texel code, so every lookup is
interpreted; a native `Map` would help there. Two ways out, not exclusive: use the jit as the working tier for interactive development (it is faster
than Lua 5.4 on most of these), and replace the tree walker with a register bytecode.

**Compile time** is dominated by the C compiler. For `fib`: reading, parsing, checking and emitting C take 17 ms together; `gcc -O2` takes
600 ms (`-O1`, the default, about 160 ms). Building the compiler itself (73,000 lines of C) takes about 75 s at `-O2`.

## Found by measuring

1. **`repeat` was quadratic.** `std/str`'s `repeat` did `out = out + s`, copying the whole text each time; `bench/lexer` at its size would
   have taken hours. Fixed (it uses a `StringBuilder`); `tests/programs/repeat_linear.texel` covers it.
2. **The front end spent 90% of its time in one function.** `texelc prof` on the compiler checking itself showed `line_col`, which scans a
   source file from its first byte, called for every IR node: quadratic in file size. Now each file's line starts are computed once and a
   position finds its line by binary search. Type-checking the compiler (30,000 lines with the library) went from **8.2 s to 0.9 s**; its
   output is byte-identical. (The frozen Nim compiler has the same problem: 9.3 s on the same input. It is not fixed there.)
3. The `self.field.push` retain/release pair above, and the `nbody` memory note, are findings that are written down, not fixed.

## First speed changes (kept small on purpose)

The rule is still: understand first, optimize late. Two things were done, both measured, neither changes what a program means:

| change | where | measured |
|---|---|---|
| failing checks are marked cold and unlikely (`TX_COLD`, `TX_UNLIKELY`), narrow signed `+ - *` use the compiler's overflow built-ins, the zero-count path of `release` is out of line, objects use `malloc` + `memset` | `runtime/rt.h`, a few lines | fib 0.74 to 0.64 s, binary_trees 0.51 to 0.44 s; the other 11 programs within noise |
| retain/release pairs the checker added "just in case" are removed when nothing between them can change what they protect | `selfhost/opt.texel`, on with `-O 2` and above (`build`'s default), or `--opt` | lexer 0.75 to 0.59 s; 4,273 of the compiler's own 6,254 retains go (68%); the analysis takes 190 ms on the compiler's source |

Not done, waiting until the language settles: a bytecode interpreter, a faster allocator, a native `Map`.

How the optimizer decides: a temporary made by `var tx_t1 = retain(self.bytes)` keeps the array alive while the next lines use it. It can
be a plain alias (no count, no release) when the value cannot change in between: a string literal has no count; a local is only changed
by an assignment in the function itself; a field `x.f` is only changed by a write to some field named `f`, here or in anything called.
Each function gets a summary of the field names, array slots and globals it may write, closed over the call graph; a call nobody can
see into (a closure, a function pointer, C) may write anything. Only the checker's own temporaries are touched: a user variable owns its
value and releases whatever it holds last (my first version missed that, and the sanitizers found it at once). `__resume` bodies
(generators, async) are left alone because their locals live across other code. It is **off by default** because a wrong elision is a
use-after-free, and the language is still changing; the test matrix runs it every time (`+opt` configurations) and
`tests/programs/opt_alias.texel` is written to crash under the sanitizers if the analysis is wrong (checked by breaking it on purpose).

## Does anything grow faster than its input? (`bench/scaling.py`)

Constant factors are the second question. The first is whether an operation is quietly quadratic, because that is what turns "slow" into
"never finishes". `bench/scaling.texel` has one timed operation of the standard library per run (string building, `join`, `split`,
`replace`, `trim`, number parsing and printing, array push/pop/extend/sort/filter, `Map` with sequential, strided and string keys, with churn
and iteration, freeing a long chain of objects, `float_repr`). `bench/scaling.py` runs each at a size and at 4x that size and prints the
exponent: 1.0 is linear, 1.1 is n log n, 2.0 is quadratic. `tests/scaling.sh` fails the full test run above 1.5.

First run: 20 of 22 were linear (0.65 to 1.16). Two were not: **`join` (2.45) and `replace` (2.32)**, both written `acc = acc + x` in a loop,
which copies the whole text for every part. Fixed with a byte buffer and a `StringBuilder`; they are now 1.02 and 0.97 (a `join` of 20,000
words went from 345 ms to under 5). Also found out by measuring: `Map`'s hash and probing are fine (strided keys, churn with removals and
iteration all scale linearly), and freeing a 300,000-object chain does not recurse once per node.

What is still quadratic **by nature**, and is not a bug: `s = s + x` in a user loop (each `+` makes a new string; use `StringBuilder`),
`insert_at`/`remove_at` at the front of an array, and `find` of a pattern that almost matches (`O(n*m)`).

`Map`'s own constant factor: a profile of the hashmap benchmark puts 69% in `Map.find`, and 22% of the run in `tx_release_` from the
retain/release pairs around `self.slots[i]`, `self.alive[e]` and `self.keys[e]`. `--opt` removes them (0.74 to 0.65 s). The checker cannot
drop them itself, because the same lowering also serves `&a[i]`, `var` arguments and assignment targets, where the hold protects a pointer.
(Since 2026-12-29 it runs at `-O 2` and above, so `build` has it.)

## Writing texel for speed: what `std/xxhash` taught (December 2026)

`std/xxhash` was written twice: first in ordinary texel (`str`, arrays, slices, classes), then the way a C programmer writes a hash (raw pointers,
`@nogc`, values in locals). Both give the reference C's output exactly; 64 MiB, best of five, same machine:

| | ordinary texel (gcc / clang) | C-style texel (gcc / clang) | reference C, scalar (gcc / clang) |
|---|---|---|---|
| XXH3 | 52 / 18 ms | 10 / 7 ms | 16 / 7 ms |
| XXH64 | 8 / 6 ms | 6 / 6 ms | 6 / 6 ms |
| XXH32 | 13 / 12 ms | 11 / 11 ms | 11 / 11 ms |

So texel written for speed is as fast as C here, with no change to the language, and the generated C gives the C compiler everything it needs. What
cost time in the first version, in order of size:

1. **`str` slices copy** (`d[i..j]` is a new string): the streaming `update` allocated 767 times per 256 calls. Raw pointers and a `memcpy` removed it.
2. **Checked integer arithmetic in index math** (`tx_add_i64` for every `i + 8`): fine for correctness, wasteful in a hot loop. Pointer arithmetic
   (`p + 8`) and the wrapping operators (`+%`, `-%=`) compile to plain C.
3. **The reference-counting calls** that surround values held in classes or arrays: `@nogc` functions work on locals and raw memory and have none.
4. **A run-time flag in a hot helper.** The first C-style version passed `le: bool` ("is this a little-endian machine") to every word load.
   gcc folded it; clang did not, and ran XXH64 and XXH32 at half speed (12 and 24 ms). Telling clang to inline harder (`-mllvm -inline-threshold=2000`)
   closed that gap, and `always_inline` on the helpers helped XXH3 only, so the flag was the cause. The fix is to ask inside the helper, with no
   parameter: `_big_endian()` looks at how a 16-bit 1 is stored, and both compilers fold it (interleaved runs against the compile-time-tag version show no
   difference). The tags `@little_endian` / `@big_endian` were tried first and were wrong for a cross compiler texelc cannot identify, which gave
   wrong hashes on big-endian CPUs: a run-time look at memory is right everywhere. **Open item for the compiler:** the generated C defines every
   function as an ordinary `extern` function (executables are now linked with `-ffunction-sections -fdata-sections -Wl,--gc-sections`, `-dead_strip` on macOS, so the functions of an imported module that nothing calls are dropped: hello world 28 KB to 13 KB, a program that bolds one word 46 KB to 18 KB at `-O2`, nothing else changes); small hot ones should be `static inline`, and the runtime's `tx_shl_*`/`tx_shr_*` `always_inline`, so the
   result does not depend on one compiler's heuristics.
5. **The `tx_nn` null checks** on every pointer arithmetic step looked costly in the generated C but cost nothing measurable (both compilers
   remove them in a loop whose pointer is never null).

Two other findings: an `if ... else if ...` that is the last statement of a function gives "one branch has a value and the other does not" (use two
`if`s), and calling a raw-pointer function needs `unsafe` even from a `@nogc` function (the checker is right, but wrapping every call in the hot
paths makes them noisy).

## The tools

| tool | what it tells you |
|---|---|
| `texelc ir --verify [--opt] FILE` | checks the IR's own rules (`ARCHITECTURE.md`, "IR rules"); not a speed tool, but what keeps an optimizer honest |
| `texelc run --stats FILE` | counters printed at exit: objects made (and how many are strings, bytes), retains, releases, frees, `alloc()` calls, array growths, checked arithmetic operations, bounds checks. Compiled and `--jit` (defines `TX_STATS`; free when off). With `--interp` it prints a **per-function profile**: calls, own time, time with callees, IR nodes run, plus the same object counts |
| `texelc prof FILE [args]` | builds with `-O2 -g` and runs `perf`: time **by library** (your program, libc, ...), **by function** (the generated names turned back into `fib`, `Account.deposit`; `tx_*` is the runtime) and **by source line** (your `.texel` lines through `#line`, or `rt.h`'s). Self time only: call graphs need `kernel.perf_event_paranoid` lowered. Needs Linux `perf` |
| `texelc build --time FILE` | how long each phase of the compiler took: read and parse, macros, type check, optimize (at `-O 2` or `--opt`), emit C, the C compiler |
| `python3 bench/run.py` | the comparison above |

Reading the output: if most of the time is in `libc` (`malloc`, `free`), the program allocates a lot; look at `--stats` objects made and
at `tx_release_`. If it is in your own functions, the by-line view says which line. If `tx_*` shows up, the runtime is doing something
per operation (a check, a retain). `tests/tools.sh` checks that the tools work.

## Pitfalls when benchmarking texel

- **gcc can fold pure recursion.** The first `fib` printed only `fib(n)`: `gcc -O2` made `fib(46)` take 3 ms, because the checked
  arithmetic left it a pure function it could transform. A global call counter (printed with the result) is a side effect it cannot
  remove, and now every implementation does the same work.
- **LuaJIT numbers are doubles**, so integers must stay below 2^53: the generator is MINSTD (`x * 48271 % 2147483647`), not a 64-bit LCG.
- **Output must match.** The runner stops on any difference, so a wrong-but-fast row cannot appear.
- **One run is noise.** 10% differences between runs on this laptop are common; read the ratios, not the digits.

## Not measured

Other machines and CPUs, macOS, Windows (the numbers are x86-64 Linux), `-O3` or `-march=native`, threads, the wasm target, programs bigger
than these (the whole-program costs of the reference counter on a real application), and texel code written for speed (arenas, `+%`,
`@nogc`), which could close part of the gap to C.
