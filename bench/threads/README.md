# What copying and checks cost between threads

`blur.texel` (+ `blur.c`, `blur.lua`) filters a 3840x2160 image 20 times. `pipeline.texel` (+ `pipeline.c`) passes 500 messages through
producer -> worker -> consumer. Build the Texel ones with `texelc build -O 2`, the C ones with `gcc -O2 -pthread`; run with the mode as
argument. Measured 2026-12-27 on an i5-3320M (2 cores, 4 threads), gcc.

## Image filter

| Version | ms |
|---|---|
| C, one thread, `-O2` / `-O3` | 522 / 76 |
| C, four threads in place, with `restrict`, `-O2` / `-O3` | 233 / 41 |
| LuaJIT with FFI arrays, one thread | 822 |
| Texel, safe arrays, `int` indexes, one thread | 1625 |
| Texel, safe arrays, `usize` indexes | 928 |
| Texel, four threads, each given a copy of its band | 2061 |
| Texel, `unsafe` pointers, `int` indexes, one thread / four in place | 959 / 488 |

Where the time goes, from editing the generated C by hand (`-O3`, one thread, `unsafe` pointers):

| Indexes | NULL check on each pointer read | ms |
|---|---|---|
| `int`, checked arithmetic | yes | 799 |
| `int`, wrapping (`+%`) | yes | 443 |
| `int`, checked arithmetic | removed | 892 |
| `int`, wrapping | removed | 72 |
| `usize` (wraps, no `+%` needed) | yes | 406 |
| `usize` | removed | 70 (four threads: 51) |

- **Texel's C can match C.** With `usize` indexes and no NULL check it does, on one thread and on four.
- **The NULL check stopped the compiler from vectorizing** (about 6x here; added with the safety work). Fixed since the table above:
  a loop that never changes a pointer (a local, or a field of a local struct) is compiled twice, and the copy without checks runs when
  the pointer is set. With `usize` indexes and `b.src` copied to a local or not, one thread now takes 81-85 ms. Pointers kept in class
  fields or globals are still checked on every read.
- **So do checked `int` arithmetic and bounds checks.** In safe code nothing removes them today.

## Pipeline

| Version | ms |
|---|---|
| C, pointer handed over (what `move` would do) / copied | 102 / 173 |
| Texel, 500 x 1 MiB | 1641 |
| Texel, 500 x 2000 small objects | 727 |

In the byte pipeline, copying 500 MiB takes about 1000 ms and the byte loop about 500 ms (measured apart). A byte array is copied one
`push` at a time (about 500 MB/s); `memcpy` would be many times faster, and should be done before `move` is judged. The queue has no
limit: the peak was 149 MB against C's 5 MB.
