# Overhead against C: what was found (2026-12-29)

Measured on an i5-3320M that was often busy, so compare pairs, not single numbers. "Overhead" here means time, memory and
binary size spent beyond what the program needs to do its job.

## Already close to C

|                                   | Texel                      | C                                      |
|-----------------------------------|----------------------------|----------------------------------------|
| hello world, stripped             | 10.9 KB                    | 10.9 KB                                |
| hello world, resident memory      | 1.9 MB                     | 1.4 MB                                 |
| `array[int]`, `array[struct]`     | 8 and 16 bytes per element | the same                               |
| `Option`, `Result`, tuples, enums | no allocation              |                                        |
| `push` in a loop, 512 MiB         | 0.7 s                      | 0.8 s for the same `push` written in C |
| float formatting (`%g`)           | no overhead seen           |                                        |

Strings and other values that cannot form a cycle never reach the cycle collector.

## Fixed

| Flaw                                                                      | Effect                                   |
|---------------------------------------------------------------------------|------------------------------------------|
| `s += x` copied the whole string each time                                | 200,000 appends: 2.9 s to 3 ms           |
| every allocation and free in a threaded program updated one shared atomic | 4 allocating threads: 0.87 s to 0.28 s   |
| `Map` lookups read the `alive` array                                      | about 8% on `bench/programs/hashmap`     |
| `Map` index entries were 8 bytes                                          | 122 MB to 79 MB on the same benchmark    |
| `slice` of a whole string, and `trim` with nothing to trim, made copies   | no allocation                            |
| `to_lower`/`to_upper` went through a `StringBuilder`                      | 3 allocations to 1                       |
| `-O 2` did not run the IR optimizer                                       | one-thread blur: more than twice as fast |

## Costs that are deliberate

- **Overflow checks.** `fib` is about 1.6 times C. The same C program with checked `+` and `-` took 1.15 s against 0.65 s, so
  the checks account for the gap. Removing them would remove a safety promise.
- **`int` is 64 bits.** A `Map[int, int]` holds 16 bytes per entry where C with `int` holds 8.

## Design costs still there (each needs a decision)

1. **No line-by-line reader.** `read_file(path).lines()` holds the whole file and every line at once; see the breakdown below.
   `for` already accepts a class with `next(): Option[T]`. Open: how a read error reaches the loop.
2. **`split` and `slice` copy.** Splitting a 26-byte line in 6 makes 7 objects. A `str` already carries its owner, so a part
   could point into the original with no copy, as in Go. The price: a small part keeps the whole text alive.
3. **The object header is 24 bytes** (count, weak count, drop function, collector index, class number). 16 bytes would save
   16 bytes on each array header and very short string, and nothing on an object with two ints (the allocator rounds up).
   It means changing the runtime, the collector and the interpreter together.
4. **Objects versus structs.** A million 2-int values cost 16 MB as `struct` and 64 MB as `class`. That is the intended
   trade, but worth saying in the documentation where people choose.
5. **Small costs seen, not pursued:** `for x in [1, 2, 3]` allocates the array each time round; a capturing closure
   allocates; `a + b + c` makes an intermediate string (an interpolated `"#{a}#{b}#{c}"` makes one string).
6. **The `hashmap` benchmark is still well behind C.** A hit reads the index, `keys` and `vals`, and the benchmark looks each
   key up twice (`get`, then store). An in-place update (`m.update(k, ...)` or similar) would halve that, and is a choice about
   the language's surface.

## Transpiler or program? (2026-12-30)

Summing the line lengths of a 36 MB file of a million lines:

| Version                                   | Peak memory | Instructions |
|-------------------------------------------|-------------|--------------|
| C, `fgets` into one buffer                | 1.6 MB      | 245 M        |
| Texel, `read_into` one buffer, no strings | 1.9 MB      | 60 M         |
| Texel, one buffer, a `str` per line       | 1.8 MB      | 231 M        |
| C, whole file and a copy per line, freed  | 139 MB      | 455 M        |
| Texel, `read_file().lines()` before       | 147 MB      | 667 M        |
| Texel, `read_file().lines()` after        | 139 MB      | 526 M        |

The memory is the program's: C asked to do the same needs the same. The extra instructions were ours:

- GCC merges `malloc` + `memset` back into `calloc`, so every string and object paid for `calloc`, and strings were zeroed before
  being overwritten.
- Freeing a string went through the general path for objects.
- `read_all` read a file over 1 MB in 64 KB strings and joined them into a second copy.

**Static functions** (applied 2026-12-30): one-file programs declare functions `static inline`, 11% fewer instructions here. The
extra inlining made GCC report `-Wmaybe-uninitialized` on tagged unions; declaring such a variable as `{0}` and then assigning
removes the false report without muting anything.

What is left of the difference is `split` and `find` as general functions (bounds checks, a 24-byte `str` returned by value) and one
copy of the whole file, from the read buffer into the `str`.

**Method, for the next case:** write the same algorithm in Texel and in C; if Texel still differs, `perf stat -e instructions:u` for
the size of the gap, `valgrind --tool=callgrind` for the function, `gdb` for the caller.

## Views for `split` and `lines` (prototype, not built)

`for part in s.split(sep)` could hand out parts that point into `s`: no allocation, no copy, no list. The compiler would do so
only when it can see that the part is never kept, and copy as today otherwise, so behaviour does not change.

- **Gain:** summing line lengths, written by hand as the loop would compile: 526 M to 79 M instructions, 139 MB to 74 MB.
- **Can the compiler tell:** yes, from the IR: a part is kept if it is retained, returned, sliced, appended to, has its pointer
  taken, or is passed to a function that does one of these (followed until nothing changes).
- **How often it would apply here:** 4 of 25 direct `for` loops in this repository; 14 keep the part (rightly), 4 pass it to the
  JSON parser, the rest take its pointer or keep it in a callee. Programs that only count, sum or parse fields would gain most.
- **Traps to handle:** `c_str` and `.ptr` expect a NUL byte a view lacks; `slice`/`trim`/`+=` can hand on the same buffer; the
  source must be held for the loop, since the body may reassign it.

## Small objects have their own allocator (2026-12-30)

`binary_trees` was twice as fast in Nim as in C with `malloc`. The difference was entirely Nim's allocator (Nim on `malloc` was
slower than C). `runtime/rt.h` now does the same for objects of 128 bytes or less, header included: cut from 64 KiB blocks, and kept
on a per-thread list by 16-byte size once freed. With it, and the optimizer looking through `x.f as T`, `binary_trees` went from
0.55 to 0.15 s (Nim 0.19, C 0.39).

- **Cost:** the memory is not returned to the system or reused for another size, so a program that makes many objects of one size,
  frees them and then makes many of another keeps both.
- **Threads:** an object freed by another thread joins that thread's list; a list longer than 512 gives half to a shared one, and a
  thread that ends hands over everything.
- **Memory checkers** cannot see into the blocks: it is off under AddressSanitizer, and `-D TX_NO_SMALL_ALLOC` turns it off for
  Valgrind (`tools/safety.sh` does).
- **Not covered:** the data of arrays (it grows with `realloc`) and the interpreter, which allocates its objects itself.

## Not looked at

Compile time (another line of work), the interpreter and the JIT (to be redesigned), macOS and Windows timings.
