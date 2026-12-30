# Benchmarks, and where the time goes

Why these exist: to know what things cost and to notice early when a design choice is taking texel in the wrong direction. They are not
there to win comparisons, and nothing here was tuned for. Rule while the language is young: **measure, understand, write it down; don't
optimize yet** (the one exception, below, was a quadratic bug, not tuning).

## The programs

`bench/programs/` has 13 programs, each written the way a programmer of that language would write it (no tricks) in **texel, C, Nim and
Lua** (the Lua files run on Lua 5.4 and LuaJIT). Each takes its size as the first argument and prints a checksum; `bench/run.py` refuses a
result unless every implementation prints exactly what the C one prints.

| program      | what it exercises                                           |
|--------------|-------------------------------------------------------------|
| fib          | function calls (with a global call counter, see "Pitfalls") |
| collatz      | 64-bit integer arithmetic and branches                      |
| sieve        | a big array of bools, strided writes                        |
| matmul       | float arrays, three nested loops, index arithmetic          |
| nbody        | structs in an array, float math, `sqrt` (Benchmarks Game)   |
| mandelbrot   | tight float loops with an early exit                        |
| fannkuch     | small integer arrays, many swaps (Benchmarks Game)          |
| sort         | a hand-written quicksort (the language, not the library)    |
| binary_trees | allocating and freeing millions of small objects            |
| hashmap      | insert and update with integer keys                         |
| strings      | build a long text with a builder, then scan its bytes       |
| lexer        | scan a long source text byte by byte, classify tokens       |
| dispatch     | a method call through an interface over mixed objects       |

## How to run

```
python3 bench/run.py                      # native sizes: c, nim, texel (-O2), texel-jit, luajit, lua
python3 bench/run.py --small              # sizes the interpreter can finish; adds texel-interp
python3 bench/run.py --only fib,sort --impls c,texel
python3 bench/run.py --resume --write     # reuse saved measurements of a stopped run; append the tables to bench/results.md
```

Times are wall-clock, best of 3 in the tables below, for the whole process. For `texel-jit` and `texel-interp` that includes start-up (the interpreter 0 s, the
jit about 0.03 s to compile). Compared: C is `gcc -std=c11 -O2`; Nim is `-d:release` (overflow and bounds checks stay on, as texel's do);
texel is `texelc build -O 2`; `texel-manual` is the same program with manual memory. Machine: Intel i5-3320M (2 cores, 4 threads, 2012), gcc 16.2, Nim 2.2.10, Lua 5.4.8, LuaJIT 2.1.

## Results

Measured 2026-12-30: the native tables at commit `394d793`, the interpreter tables at `a47378c`. Every run made with `--write` is added to `bench/results.md` with its date and commit; that
file is not tracked by git.

### Compiled and jitted code (native sizes: C takes 0.2 to 0.4 s)

| program               | c s  | nim s | texel s | texel-manual s | texel-jit s | luajit s | lua s | nim/c | texel/c | texel-manual/c | texel-jit/c | luajit/c | lua/c |
|-----------------------|-----:|------:|--------:|---------------:|------------:|---------:|------:|------:|--------:|---------------:|------------:|---------:|------:|
| fib (n=40)            | 0.27 | 0.55  | 0.33    | -              | 3.64        | 3.26     | 19.17 | 2.0x  | 1.2x    | -              | 13.3x       | 11.9x    | 70.2x |
| collatz (n=1000000)   | 0.20 | 0.35  | 0.35    | -              | 4.84        | 0.69     | 8.07  | 1.8x  | 1.8x    | -              | 24.7x       | 3.5x     | 41.1x |
| sieve (n=20000000)    | 0.40 | 0.42  | 0.42    | -              | 1.01        | 0.87     | 2.74  | 1.0x  | 1.0x    | -              | 2.5x        | 2.2x     | 6.8x  |
| matmul (n=500)        | 0.22 | 0.54  | 0.23    | 0.23           | 0.86        | 0.78     | 5.58  | 2.5x  | 1.1x    | 1.1x           | 3.9x        | 3.6x     | 25.5x |
| nbody (n=3000000)     | 0.33 | 0.33  | 0.40    | 0.34           | 3.30        | 0.97     | 16.71 | 1.0x  | 1.2x    | 1.0x           | 10.0x       | 2.9x     | 50.4x |
| mandelbrot (n=2000)   | 0.40 | 0.41  | 0.40    | -              | 0.91        | 0.45     | 12.71 | 1.0x  | 1.0x    | -              | 2.3x        | 1.1x     | 31.8x |
| fannkuch (n=10)       | 0.23 | 0.34  | 0.28    | -              | 2.19        | 0.66     | 5.01  | 1.5x  | 1.2x    | -              | 9.7x        | 2.9x     | 22.1x |
| sort (n=3000000)      | 0.29 | 0.35  | 0.35    | -              | 1.54        | 0.77     | 3.12  | 1.2x  | 1.2x    | -              | 5.2x        | 2.6x     | 10.6x |
| binary_trees (n=16)   | 0.40 | 0.20  | 0.16    | 0.45           | 1.00        | 0.69     | 2.31  | 0.5x  | 0.4x    | 1.1x           | 2.5x        | 1.7x     | 5.7x  |
| hashmap (n=3000000)   | 0.33 | 0.61  | 0.52    | 0.35           | 1.82        | 0.52     | 1.13  | 1.9x  | 1.6x    | 1.1x           | 5.5x        | 1.6x     | 3.5x  |
| strings (n=3000000)   | 0.26 | 0.22  | 0.14    | 0.26           | 1.16        | 0.34     | 4.36  | 0.8x  | 0.5x    | 1.0x           | 4.4x        | 1.3x     | 16.7x |
| lexer (n=1000000)     | 0.30 | 0.37  | 0.34    | 0.31           | 5.14        | 1.40     | 19.54 | 1.2x  | 1.1x    | 1.0x           | 17.0x       | 4.6x     | 64.5x |
| dispatch (n=50000)    | 0.15 | 0.32  | 0.15    | -              | 1.17        | 1.05     | 3.43  | 2.1x  | 1.0x    | -              | 7.7x        | 6.8x     | 22.4x |
| std_print (n=1000000) | 0.13 | -     | 0.09    | -              | 0.27        | -        | -     | -     | 0.7x    | -              | 2.1x        | -        | -     |
| std_sqrt (n=20000000) | 0.09 | -     | 0.09    | -              | 0.33        | -        | -     | -     | 1.0x    | -              | 3.6x        | -        | -     |
| std_find (n=20000)    | 0.01 | -     | 0.01    | -              | 0.05        | -        | -     | -     | 0.6x    | -              | 3.5x        | -        | -     |
| std_file (n=20000)    | 0.12 | -     | 0.07    | -              | 0.36        | -        | -     | -     | 0.6x    | -              | 2.9x        | -        | -     |
| std_json (n=100000)   | 0.18 | -     | 0.14    | -              | 0.80        | -        | -     | -     | 0.8x    | -              | 4.4x        | -        | -     |

Peak memory in MB:

| program      | c MB | nim MB | texel MB | texel-manual MB | texel-jit MB | luajit MB | lua MB |
|--------------|-----:|-------:|---------:|----------------:|-------------:|----------:|-------:|
| fib          | 2    | 2      | 2        | -               | 11           | 3         | 3      |
| collatz      | 2    | 2      | 2        | -               | 11           | 3         | 3      |
| sieve        | 21   | 21     | 21       | -               | 30           | 259       | 515    |
| matmul       | 8    | 8      | 8        | 8               | 17           | 9         | 15     |
| nbody        | 2    | 2      | 2        | 2               | 67           | 3         | 3      |
| mandelbrot   | 2    | 2      | 2        | -               | 11           | 3         | 3      |
| fannkuch     | 2    | 2      | 2        | -               | 11           | 3         | 3      |
| sort         | 14   | 25     | 25       | -               | 34           | 35        | 67     |
| binary_trees | 6    | 6      | 8        | 6               | 18           | 40        | 23     |
| hashmap      | 66   | 194    | 77       | 130             | 87           | 59        | 75     |
| strings      | 24   | 79     | 46       | 24              | 55           | 111       | 344    |
| lexer        | 96   | 96     | 95       | 95              | 105          | 190       | 190    |
| dispatch     | 2    | 2      | 2        | -               | 11           | 3         | 3      |
| std_print    | 2    | -      | 2        | -               | 11           | -         | -      |
| std_sqrt     | 2    | -      | 2        | -               | 67           | -         | -      |
| std_find     | 2    | -      | 2        | -               | 11           | -         | -      |
| std_file     | 2    | -      | 3        | -               | 81           | -         | -      |
| std_json     | 53   | -      | 69       | -               | 135          | -         | -      |

### The interpreter (small sizes, so it finishes)

| program              | c s  | nim s | texel s | texel-manual s | texel-jit s | texel-interp s | luajit s | lua s | nim/c | texel/c | texel-manual/c | texel-jit/c | texel-interp/c | luajit/c | lua/c |
|----------------------|-----:|------:|--------:|---------------:|------------:|---------------:|---------:|------:|------:|--------:|---------------:|------------:|---------------:|---------:|------:|
| fib (n=30)           | 0.01 | 0.01  | 0.01    | -              | 0.08        | 3.52           | 0.03     | 0.16  | 1.8x  | 1.4x    | -              | 14.5x       | 650.2x         | 6.4x     | 30.2x |
| collatz (n=60000)    | 0.01 | 0.02  | 0.03    | -              | 0.28        | 3.45           | 0.04     | 0.39  | 1.6x  | 2.1x    | -              | 22.7x       | 282.8x         | 3.6x     | 31.7x |
| sieve (n=1000000)    | 0.01 | 0.01  | 0.01    | -              | 0.09        | 1.95           | 0.04     | 0.12  | 1.3x  | 1.3x    | -              | 8.8x        | 200.2x         | 4.0x     | 12.4x |
| matmul (n=100)       | 0.00 | 0.01  | 0.01    | 0.01           | 0.05        | 1.17           | 0.01     | 0.05  | 1.5x  | 1.3x    | 1.3x           | 12.1x       | 282.2x         | 2.5x     | 11.8x |
| nbody (n=40000)      | 0.01 | 0.01  | 0.01    | 0.01           | 0.13        | 8.20           | 0.02     | 0.23  | 1.1x  | 1.2x    | 1.0x           | 16.2x       | 998.6x         | 2.2x     | 27.7x |
| mandelbrot (n=300)   | 0.01 | 0.01  | 0.01    | -              | 0.07        | 3.61           | 0.02     | 0.29  | 1.0x  | 0.9x    | -              | 5.3x        | 273.4x         | 1.5x     | 21.7x |
| fannkuch (n=9)       | 0.02 | 0.03  | 0.03    | -              | 0.23        | 13.26          | 0.07     | 0.45  | 1.4x  | 1.3x    | -              | 9.6x        | 560.0x         | 3.1x     | 19.0x |
| sort (n=150000)      | 0.02 | 0.02  | 0.02    | -              | 0.12        | 2.98           | 0.04     | 0.14  | 0.9x  | 0.9x    | -              | 4.9x        | 124.2x         | 1.8x     | 5.9x  |
| binary_trees (n=12)  | 0.02 | 0.01  | 0.02    | 0.02           | 0.11        | 1.67           | 0.04     | 0.10  | 0.6x  | 1.2x    | 1.2x           | 5.2x        | 82.0x          | 1.8x     | 5.1x  |
| hashmap (n=100000)   | 0.01 | 0.02  | 0.01    | 0.01           | 0.10        | 4.97           | 0.02     | 0.03  | 1.9x  | 1.0x    | 1.3x           | 8.9x        | 456.9x         | 1.4x     | 2.7x  |
| strings (n=100000)   | 0.01 | 0.01  | 0.01    | 0.01           | 0.09        | 1.61           | 0.01     | 0.11  | 1.0x  | 0.7x    | 1.0x           | 7.4x        | 132.1x         | 1.1x     | 9.2x  |
| lexer (n=10000)      | 0.01 | 0.01  | 0.01    | 0.01           | 0.10        | 4.52           | 0.02     | 0.20  | 1.0x  | 1.0x    | 0.9x           | 13.6x       | 597.6x         | 2.5x     | 26.3x |
| dispatch (n=1000)    | 0.01 | 0.01  | 0.01    | -              | 0.07        | 4.19           | 0.03     | 0.07  | 1.7x  | 1.1x    | -              | 11.5x       | 643.3x         | 3.9x     | 11.4x |
| std_print (n=50000)  | 0.01 | -     | 0.01    | -              | 0.05        | 0.07           | -        | -     | -     | 0.7x    | -              | 3.7x        | 5.1x           | -        | -     |
| std_sqrt (n=1000000) | 0.01 | -     | 0.01    | -              | 0.10        | 0.99           | -        | -     | -     | 1.0x    | -              | 11.5x       | 114.1x         | -        | -     |
| std_find (n=100)     | 0.00 | -     | 0.00    | -              | 0.04        | 0.02           | -        | -     | -     | 1.0x    | -              | 12.2x       | 6.6x           | -        | -     |
| std_file (n=1000)    | 0.01 | -     | 0.02    | -              | 0.19        | 0.64           | -        | -     | -     | 1.3x    | -              | 15.4x       | 53.2x          | -        | -     |
| std_json (n=2000)    | 0.01 | -     | 0.01    | -              | 0.13        | 1.30           | -        | -     | -     | 1.0x    | -              | 19.8x       | 190.5x         | -        | -     |

Peak memory in MB:

| program      | c MB | nim MB | texel MB | texel-manual MB | texel-jit MB | texel-interp MB | luajit MB | lua MB |
|--------------|-----:|-------:|---------:|----------------:|-------------:|----------------:|----------:|-------:|
| fib          | 2    | 2      | 2        | -               | 11           | 9               | 3         | 3      |
| collatz      | 2    | 2      | 2        | -               | 11           | 9               | 3         | 3      |
| sieve        | 3    | 3      | 3        | -               | 13           | 11              | 11        | 19     |
| matmul       | 2    | 2      | 3        | 2               | 12           | 10              | 3         | 4      |
| nbody        | 2    | 2      | 2        | 2               | 68           | 65              | 3         | 3      |
| mandelbrot   | 2    | 2      | 2        | -               | 12           | 9               | 3         | 3      |
| fannkuch     | 2    | 2      | 2        | -               | 12           | 9               | 3         | 3      |
| sort         | 3    | 3      | 3        | -               | 13           | 12              | 5         | 7      |
| binary_trees | 2    | 2      | 2        | 2               | 12           | 10              | 5         | 4      |
| hashmap      | 4    | 8      | 3        | 6               | 13           | 12              | 5         | 5      |
| strings      | 3    | 4      | 3        | 3               | 13           | 12              | 6         | 13     |
| lexer        | 3    | 3      | 3        | 3               | 13           | 11              | 5         | 5      |
| dispatch     | 2    | 2      | 2        | -               | 11           | 9               | 3         | 3      |
| std_print    | 2    | -      | 2        | -               | 11           | 9               | -         | -      |
| std_sqrt     | 2    | -      | 2        | -               | 67           | 64              | -         | -      |
| std_find     | 2    | -      | 2        | -               | 12           | 9               | -         | -      |
| std_file     | 2    | -      | 2        | -               | 82           | 79              | -         | -      |
| std_json     | 3    | -      | 4        | -               | 74           | 73              | -         | -      |

(`nbody` uses 64 MB under the jit and the interpreter because `import std/math` makes the compiler read `<math.h>` through libclang in the
same process; the compiled program does not carry it.)

## What this says

**Compiled texel** is within 1.3x of C, or ahead of it, on 11 of the 13 programs, at 1.6x to 1.8x on the other two (hashmap, collatz), and
at or ahead of Nim on all 13. `binary_trees` is at 0.4x because small objects have their own allocator, which the C program does not
(`docs/OVERHEAD.md`). What is left:

| cost                   | where it shows                                   | what it is                                                                     |
|------------------------|--------------------------------------------------|--------------------------------------------------------------------------------|
| checked arithmetic     | collatz 1.8x (Nim 1.8x)                          | every `+ - *` has a branch. It rose from 1.6x, not yet profiled                |
| `Map` written in texel | hashmap 1.6x (Nim 1.9x); 1.1x with manual memory | keys, values and flags are separate arrays, so a lookup touches several places |

**The jit (TinyCC)** is 2.2x to 27x slower than `gcc -O2`, because TinyCC does not optimise. Against Lua 5.4 it is 1.7x to 14x faster on
twelve programs and 1.6x slower on hashmap. **LuaJIT is faster than texel's jit on every program**, by 1.1x (sieve, matmul) to 7x (collatz).

**The interpreter** is **about 80x to 1000x slower than C** (C's small-size times are 0.01 s apart, so those ratios are rough) **and 9x to
170x slower than Lua 5.4, typically about 20x**. It is a tree walker over the IR; `hashmap` is the worst because `Map` is itself texel code.
It is to be redesigned, not tuned.

**Compile time** is dominated by the C compiler. For `fib`: reading, parsing, checking and emitting C take 17 ms together; `gcc -O2` takes
600 ms (`-O1`, the default, about 160 ms). Building the compiler itself (73,000 lines of C) takes about 75 s at `-O2`.

## Found by measuring

1. **`repeat` was quadratic.** `std/str`'s `repeat` did `out = out + s`, copying the whole text each time; `bench/lexer` at its size would
   have taken hours. Fixed (it uses a `StringBuilder`); `tests/programs/repeat_linear.texel` covers it.
2. **The front end spent 90% of its time in one function.** `texelc prof` on the compiler checking itself showed `line_col`, which scans a
   source file from its first byte, called for every IR node: quadratic in file size. Now each file's line starts are computed once and a
   position finds its line by binary search. Type-checking the compiler (30,000 lines with the library) went from **8.2 s to 0.9 s**; its
   output is byte-identical. (The frozen Nim compiler has the same problem: 9.3 s on the same input. It is not fixed there.)
3. The `self.field.push` retain/release pair (removed since by the optimizer, below) and the `nbody` memory note were written down.

## First speed changes (kept small on purpose)

The rule is still: understand first, optimize late. Two things were done, both measured, neither changes what a program means:

| change                                                                                                                                                                                                                | where                                                                          | measured                                                                                                                     |
|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------|
| failing checks are marked cold and unlikely (`TX_COLD`, `TX_UNLIKELY`), narrow signed `+ - *` use the compiler's overflow built-ins, the zero-count path of `release` is out of line, objects use `malloc` + `memset` | `runtime/rt.h`, a few lines                                                    | fib 0.74 to 0.64 s, binary_trees 0.51 to 0.44 s; the other 11 programs within noise                                          |
| retain/release pairs the checker added "just in case" are removed when nothing between them can change what they protect                                                                                              | `selfhost/opt.texel`, on with `-O 2` and above (`build`'s default), or `--opt` | lexer 0.75 to 0.59 s; 4,273 of the compiler's own 6,254 retains go (68%); the analysis takes 190 ms on the compiler's source |

Since 2026-12-30 the optimizer also looks through the null check of `x.f as T`; before, it kept a count around every such read
(binary_trees: 0.61 to 0.49 s).

Not done, waiting until the language settles: a bytecode interpreter, a native `Map`.

How the optimizer decides: a temporary made by `var tx_t1 = retain(self.bytes)` keeps the array alive while the next lines use it. It can
be a plain alias (no count, no release) when the value cannot change in between: a string literal has no count; a local is only changed
by an assignment in the function itself; a field `x.f` is only changed by a write to some field named `f`, here or in anything called.
Each function gets a summary of the field names, array slots and globals it may write, closed over the call graph; a call nobody can
see into (a closure, a function pointer, C) may write anything. Only the checker's own temporaries are touched: a user variable owns its
value and releases whatever it holds last (my first version missed that, and the sanitizers found it at once). `__resume` bodies
(generators, async) are left alone because their locals live across other code. It is on at `-O 2` and above; the test matrix runs it every time (`+opt` configurations) and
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

`s = s + x` in a loop now appends in place and is linear. Still quadratic **by nature**: putting text or elements at the front
(`s = x + s`, `insert_at(0, x)`, `remove_at(0)`; since 2026-12-30 the last two move memory in one call), `array.has` in a loop, and
`find` of a pattern that almost matches (`O(n*m)`).

## Writing texel for speed: what `std/xxhash` taught (December 2026)

`std/xxhash` was written twice: first in ordinary texel (`str`, arrays, slices, classes), then the way a C programmer writes a hash (raw pointers,
`@nogc`, values in locals). Both give the reference C's output exactly; 64 MiB, best of five, same machine:

|       | ordinary texel (gcc / clang) | C-style texel (gcc / clang) | reference C, scalar (gcc / clang) |
|-------|------------------------------|-----------------------------|-----------------------------------|
| XXH3  | 52 / 18 ms                   | 10 / 7 ms                   | 16 / 7 ms                         |
| XXH64 | 8 / 6 ms                     | 6 / 6 ms                    | 6 / 6 ms                          |
| XXH32 | 13 / 12 ms                   | 11 / 11 ms                  | 11 / 11 ms                        |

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

| tool                              | what it tells you                                                                                                                                                                                                                                                                                                                                                               |
|-----------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `texelc ir --verify [--opt] FILE` | checks the IR's own rules (`ARCHITECTURE.md`, "IR rules"); not a speed tool, but what keeps an optimizer honest                                                                                                                                                                                                                                                                 |
| `texelc run --stats FILE`         | counters printed at exit: objects made (and how many are strings, bytes), retains, releases, frees, `alloc()` calls, array growths, checked arithmetic operations, bounds checks. Compiled and `--jit` (defines `TX_STATS`; free when off). With `--interp` it prints a **per-function profile**: calls, own time, time with callees, IR nodes run, plus the same object counts |
| `texelc prof FILE [args]`         | builds with `-O2 -g` and runs `perf`: time **by library** (your program, libc, ...), **by function** (the generated names turned back into `fib`, `Account.deposit`; `tx_*` is the runtime) and **by source line** (your `.texel` lines through `#line`, or `rt.h`'s). Self time only: call graphs need `kernel.perf_event_paranoid` lowered. Needs Linux `perf`                |
| `texelc build --time FILE`        | how long each phase of the compiler took: read and parse, macros, type check, optimize (at `-O 2` or `--opt`), emit C, the C compiler                                                                                                                                                                                                                                           |
| `python3 bench/run.py`            | the comparison above                                                                                                                                                                                                                                                                                                                                                            |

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
