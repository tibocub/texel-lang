# Overhead against C: what was found (2026-12-29)

Measured on an i5-3320M that was often busy, so compare pairs, not single numbers. "Overhead" here means time, memory and
binary size spent beyond what the program needs to do its job.

## Already close to C

| | Texel | C |
|---|---|---|
| hello world, stripped | 10.9 KB | 10.9 KB |
| hello world, resident memory | 1.9 MB | 1.4 MB |
| `array[int]`, `array[struct]` | 8 and 16 bytes per element | the same |
| `Option`, `Result`, tuples, enums | no allocation | |
| `push` in a loop, 512 MiB | 0.7 s | 0.8 s for the same `push` written in C |
| float formatting (`%g`) | no overhead seen | |

Strings and other values that cannot form a cycle never reach the cycle collector.

## Fixed

| Flaw | Effect |
|---|---|
| `s += x` copied the whole string each time | 200,000 appends: 2.9 s to 3 ms |
| every allocation and free in a threaded program updated one shared atomic | 4 allocating threads: 0.87 s to 0.28 s |
| `Map` lookups read the `alive` array | about 8% on `bench/programs/hashmap` |
| `Map` index entries were 8 bytes | 122 MB to 79 MB on the same benchmark |
| `slice` of a whole string, and `trim` with nothing to trim, made copies | no allocation |
| `to_lower`/`to_upper` went through a `StringBuilder` | 3 allocations to 1 |
| `-O 2` did not run the IR optimizer | one-thread blur: more than twice as fast |

## Costs that are deliberate

- **Overflow checks.** `fib` is about 1.6 times C. The same C program with checked `+` and `-` took 1.15 s against 0.65 s, so
  the checks account for the gap. Removing them would remove a safety promise.
- **`int` is 64 bits.** A `Map[int, int]` holds 16 bytes per entry where C with `int` holds 8.

## Design costs still there (each needs a decision)

1. **No line-by-line reader.** `read_file(path).lines()` on a 36 MB file of a million lines used 147 MB and 0.31 s; C with
   `fgets` used 1.6 MB and 0.04 s. `for` already accepts a class with `next(): Option[T]`, so a reader is little code. Open: what
   happens when a read fails halfway. Ending the loop quietly loses data; a plain `f.read_line(): Result[Option[str], IoError]`
   is explicit but verbose in a loop.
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

## Not looked at

Compile time (another line of work), the interpreter and the JIT (to be redesigned), macOS and Windows timings.
