# Threads and async: plan

Nothing here is built. It plans how to stop forcing copies between threads and what async still needs. What exists today is described in
`FEATURES.md` and, with the reasons, in `DESIGN.md` ("Concurrency").

## Constraints

- **Lightweight and optional:** a program that imports neither `std/async` nor `std/thread` carries none of it.
- **No libuv**, and no other library. Texel does not use one today.
- **Every target:** native, the interpreter, the JIT, wasm, and later small machines without threads. A program that uses a feature
  a target lacks runs it one step at a time where that gives the same result, or fails to compile; never silently differs.
- **No data race in safe code.** Reference counts stay non-atomic, so two threads never count the same object.

## What we have

- `async fn` / `await`: stackless, lowered before the backends, a scheduler and channels written in Texel (`std/async`). Works on
  every backend. Stackless is the right base for wasm, which cannot switch stacks cheaply.
- Threads that share nothing: the argument and the result are deep copies; `Mailbox[T]` copies each message.

## Ideas to take from Goose (concepts, not code)

Goose's notes are research, partly built (`~/Code/goose/docs/design/child_threads.md`, `coroutines.md`). Their useful points:

1. **Copying is the cost that matters on big data.** Their measurement, 128 MB transformed 20 times on 8 cores: 151 ms on one core,
   418 ms with workers fed through queues, 50 ms with workers reading and writing in place.
2. **While the parent waits, children may read its data.** Nothing can free or change it, so no counting and no locks are needed.
3. **Writes are safe when each iteration owns its part:** element `i`, or chunk `i`.
4. **Reuse threads.** Creating one costs tens of microseconds; waking a parked one is far cheaper.
5. **One event loop per thread**, and only messages between them. Texel already has this shape.

## Proposal: three ways to hand data to a thread

| Way | For | How it stays safe | Where without threads |
|---|---|---|---|
| copy (today) | small messages | nothing shared | same |
| **move** | a big buffer or a whole structure handed over | checked when run: nothing else refers to it | same check, same result |
| **parallel loop** | one job split over cores, in place | the parent waits; the body follows rules the compiler checks | runs in order |

**Move.** For an array of plain data (bytes, numbers, plain structs) the check is one comparison: is the array's count 1? That covers
image, audio, file and vertex buffers. For a graph of objects it means walking it and comparing counts with the references found inside,
which may cost nearly as much as copying: measure before building that part. If something else still refers to the value, the program
stops (never copies in silence, so the cost stays visible).

**Parallel loop.** First version, deliberately narrow:

- the body reads arrays and values of plain data from the function around it,
- it writes only `out[i]` of an array, or its own locals,
- it does not create, keep or release a counted object that existed before the loop, so counts are never touched by two threads,
- an array written may not also be read at another index (the compiler must know two names are not the same array).

It waits for all workers before going on. Sharing anything longer than one loop (`shared`, frozen data with atomic counts) is left out
until a real program needs it.

## Async: what is missing

| Gap | Note |
|---|---|
| waiting on sockets and files | a small layer over `poll` (POSIX) and `WSAPoll` (Windows); `epoll`, `kqueue`, IOCP only if measurements ask |
| being woken by another thread | `recv_async` looks again every 2 ms today |
| blocking C calls | `run_blocking(f)` on a small pool of workers |
| `select`, timeouts, cancellation | library work; dropping a task already releases what it holds |
| the browser | `run` waits in a loop, which freezes a page. The scheduler must also be driven one step at a time by the host's event loop. Decide this before adding I/O, so event sources are written for both |

## Targets

| Target | async | threads | move | parallel loop |
|---|---|---|---|---|
| native | yes | yes | yes | parallel |
| interpreter, JIT | yes | run at once | yes | in order |
| wasm in a page with cross-origin isolation | yes, driven by the page | possible, not decided | yes | parallel if threads are on |
| wasm otherwise, bare metal | yes | run at once | yes | in order |

A known bug to fix on the way: where a worker runs at once, it shares the starter's globals, unlike a real thread (`DESIGN.md`).

## Study before building

The first two are written and measured (`bench/threads/`): copying is real but `memcpy` comes first, and safety checks cost more than
threads do (`GOOSE_IDEAS.md`).

Write these as programs with today's Texel, and measure where time and memory go:

1. an image filter over a large buffer (copy against in place),
2. a pipeline of workers passing large messages (copy against move),
3. a server with many idle connections (memory per task, wake-up delay),
4. a game frame: particles updated in parallel while a file loads,
5. the same in a browser.

## Order

1. The programs above (the first two are written).
2. The event layer over `poll` and `WSAPoll`, built for a blocking loop and a host loop alike: sockets first, child processes
   soon after. It comes before threads because a shell (`std/repl`) or a peer needs it, and because it works in the interpreter,
   where threads do not run at once. `std/repl` already runs tasks while it waits for keys, and should wait on this layer.
3. Move for arrays of plain data.
4. A reused pool of workers, then the parallel loop, and waking across threads.

Later, if `spawn(f())` inside an `action()` grates: async closures, so a block can `await` directly.

## Syntax

To be chosen together when each is built; placeholders only:

```
let t = spawn_thread(blur, move(pixels))

parallel for i in 0..out.len
  out[i] = shade(input[i])
```
