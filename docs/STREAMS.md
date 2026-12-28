# Streams (design, not built)

## What people like and dislike elsewhere

From blog posts, forum threads and `streamx`'s README (not surveys), plus where noted my own knowledge.

| Where | Disliked | What we do about it |
|---|---|---|
| Node | `.pipe()` loses errors and leaks the other streams | errors are results that travel down the pipeline; every stage is closed |
| Node | backpressure by hand (`write` returns false, `drain`) | pull only: nothing is read until asked for, `write` waits |
| Node | two modes (bytes, objects), many events and states | one generic stream; no events |
| Web streams | reader locks, a promise per step, speed | no locks; bytes travel in chunks |
| Rust | pinning, a dropped `next()` future loses data | a fiber waits in place; no future is dropped |
| Go | `bufio.Scanner` stops at 64 KiB and looks like a normal end | a line over the limit is an error |
| Java | pipelines hard to debug | a `for` loop stays first class; a stage is an ordinary function |

Kept: Go's tiny read/write contract; `streamx`'s guaranteed open-once, close-once lifecycle and one `pipeline` that
cleans up everything; explicit chunk batching for speed (James Snell's critique of web streams).

## Design

- **Source:** `next(): Result[Option[T], str]` and `close()`. `for await x in s?` already takes it.
- **Sink:** `write(v): Result[Unit, str]` and `close(): Result[Unit, str]` (flushes, so a failed flush is seen).
- **Stage:** a function from a source to a source (`lines`, `map`, `filter`, `take`). No Transform class.
- **End:** `pipe(source, sink)`, `collect(source)`, or a loop. All close every stage, on success, error,
  cancellation or `break`.
- **Queues:** none, except `buffer(n)`, which reads ahead in a task with a size you choose.
- **Sources:** connections, child processes, files, stdin, arrays, channels.

## Measured (prototype built from closures)

3,000,000 items through four stages: 154 ms compiled (about 50 ns an item; a hand loop 3 ms). Interpreted it is about
50 us an item, against 0.3 us for a loop turn: fine per chunk, slow per line. The cause is not profiled.

## Compiler work found

- `conn |> lines()?` is read as `?` on the last call; in a `for await` it has to belong to the loop.
- No generic methods, so `conn.lines().map(f)` cannot be written yet.
- No generic interfaces, so your own class cannot be declared a `Source[T]`; it would be wrapped in a closure.
