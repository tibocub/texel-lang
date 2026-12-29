# What copying and checks cost between threads

`blur.texel` (+ `blur.c`, `blur.lua`) filters a 3840x2160 image 20 times. `pipeline.texel` (+ `pipeline.c`) passes 500 messages through
producer -> worker -> consumer. Build the Texel ones with `texelc build -O 2`, the C ones with `gcc -O2 -pthread`; run with the mode as
argument. Measured 2026-12-27 on an i5-3320M (2 cores, 4 threads), gcc.

## With `parallel for`, `parallel sum` and `move` (2026-12-29)

Looking into the worst rows below the same day:

| Test | Before | After | What it was |
|---|---|---|---|
| `loops short-par` | 320-350 | 72-80 | the core count was asked of the system on every loop (6 us); threads now also spin briefly before sleeping |
| `blur one` with `--opt` | 1370-1500 | 630-750 | a reference count taken on every write through a `var` array (only `--opt` removes it), which also kept the bounds check from being done once; the check now sees through `let i = row + x` |
| `blur one` without `--opt` | 1370-1500 | 1430-1570 | unchanged |
| a fill of 500 MiB by `push` (not yet fixed) | 1185 | 140 by hand | `push` reloads length and data each time; there is no filled-array call |
| a byte flip loop | 400 | 29 | the data pointer was read again after every byte stored |

Same machine (2 cores, 4 threads), `texelc build -O 2` against `gcc -O2 -pthread -fopenmp`. It was not idle, so take these
as good to about 20%. The older tables below are from before these features.

| Test | Texel ms | C ms |
|---|---|---|
| `blur one` | 1370 | 540 |
| `blur par` (checked `parallel for` over pixels) / `parrows` (`unsafe`, over rows) | 440 / 420 | `omp` 330 |
| `loops uneven-par` / `uneven-chunk` | 82 / 79 | 119 / 78 |
| `loops sum-par` | 158 | 111 |
| `loops short-par` (20000 tiny loops; the plain loop takes 13 and 6) | 320-350 | 37 idle, 390 passive, 800-940 loaded |
| `pipeline move` | 1200 | 98 |
| `studio` (all the features together) | 1220-1310 | 1530-1680, or 1000 with `OMP_WAIT_POLICY=passive` |

- **Waking the pool costs about 16 us a loop.** OpenMP's threads spin while waiting, which is far cheaper on an idle
  machine and worse on a busy one.
- **`move` itself is not the pipeline's cost:** filling the 500 arrays one `push` at a time takes about 1180 ms of it.
- **Found and fixed by writing these:** `move` had added a second test to every checked array read (`blur one` went from
  1.7 to 2.1 s; now 1.4); `parallel sum` did not check bounds once per piece; a constant named `T` broke `array[T]` in the
  library; a struct holding an inline string or array could not be sent to a thread.
- **Rough edges still there:** `Pool.add` wants inline array fields given; an inline array field of a pooled value must be
  copied out before indexing; `parse_int` gives `i64`, which does not mix with `int` without `as`; there is no quick way to
  make a filled array.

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
