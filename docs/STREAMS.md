# Streams (`std/stream`)

## What people like and dislike elsewhere

From blog posts, forum threads and `streamx`'s README (not surveys), plus where noted my own knowledge.

| Where       | Disliked                                                    | What we do about it                                                     |
|-------------|-------------------------------------------------------------|-------------------------------------------------------------------------|
| Node        | `.pipe()` loses errors and leaks the other streams          | errors are results that travel down the pipeline; every stage is closed |
| Node        | backpressure by hand (`write` returns false, `drain`)       | pull only: nothing is read until asked for, `write` waits               |
| Node        | two modes (bytes, objects), many events and states          | one generic stream; no events                                           |
| Web streams | reader locks, a promise per step, speed                     | no locks; bytes travel in chunks                                        |
| Rust        | pinning, a dropped `next()` future loses data               | a fiber waits in place; no future is dropped                            |
| Go          | `bufio.Scanner` stops at 64 KiB and looks like a normal end | a line over the limit is an error                                       |
| Java        | pipelines hard to debug                                     | a `for` loop stays first class; a stage is an ordinary function         |

Kept: Go's tiny read/write contract; `streamx`'s guaranteed open-once, close-once lifecycle and one `pipeline` that
cleans up everything; explicit chunk batching for speed (James Snell's critique of web streams).

## Design

- **Source:** `next(): Result[Option[T], str]`. **Sink:** `write(v)` and `finish()` (flushes, so a failed flush is seen).
- **Stage:** a method of `Stream[T]` (`map`, `try_map`, `filter`, `take`), each giving a new stream. No Transform class.
  Methods rather than free functions: `map`, `filter`, `take` and `lines` are already array and string functions, and
  there is no overloading.
- **End:** `pipe(sink)`, `collect()`, or a `for await` loop.
- **No `close()`** (changed while building): a stage holds its source, and reference counting closes the connection, file
  or program when the last reference goes. Closing in `pipe` would have killed a child process used as a sink.
- **Not built:** `buffer(n)` (read ahead in a task), standard input, batching.

## Measured

3,000,000 items through three stages: 0.11 s compiled (about 37 ns an item). Interpreted: 100,000 items in 3.7 s, about
37 us an item: fine per chunk, slow per line. The cause is not profiled.
