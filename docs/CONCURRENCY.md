# Tasks and threads: design

**Status: steps 1 to 4 of the build order are built, and, of step 5, TCP (`std/net`) and child processes (`std/process`)** (`spawn`, `wait`, `tasks`, cancellation, `await`, `fn await`, channels,
`std/repl`; compiled and interpreted; see `FEATURES.md`). The rest is design. `async fn` and `std/async` are gone.

## Goals

- Waiting code that reads like ordinary code, and is easy to get right.
- The same behaviour compiled, in the JIT, in the interpreter, natively, on Windows and in wasm.
- No data race in safe code. No libuv or other runtime library. No cost for programs that use neither tasks nor threads.

## Tasks

```
fn handle(conn: net.Conn)
  defer conn.close()
  for chunk in conn                 # waits here; other tasks run
    conn.write(chunk)?

fn main()
  for conn in net.listen(8080)?
    spawn handle(conn)              # the only thing that creates concurrency
```

- A call that waits is written like any call. No `async`, no `await`.
- `spawn f(x)` starts a task and gives a handle; `t.wait()` gives the result. The new task first runs when the current one
  waits or ends: `spawn` itself never switches.
- Tasks take turns: one runs until it waits. Nothing interrupts it, so no locks are needed between tasks of a thread.
- Each task has its own stack, so it can wait at any depth, through function values, interfaces and C callbacks.
- `Chan[T]` passes values between tasks (`for msg in ch`).
- `@nowait` on a function or block (like `@nogc`): a compile error if anything inside may wait. For code that must see shared
  data unchanged.

### Structured: `tasks`

```
tasks
  spawn download(a)
  spawn download(b)
# both have finished here
```

- A block ends only when every task spawned in it, also by the functions it calls, has finished or been cancelled.
- If one fails (returns `err`) the others are cancelled and the block reports that error.
- A task meant to outlive its block is asked for by name (`spawn background f()`).
- A panic ends the program, as today. Restarting failed tasks (Erlang) is not planned.

**Decided 1:** a `spawn` outside any `tasks` block. Proposed: it belongs to the nearest enclosing block, or else the program, which
waits for it at the end of `main`. Alternative: a compile error.

**Decided 2:** how a block reports a failure. Proposed: `tasks?`, returning the error from the enclosing function, visibly, as `?`
does. Alternative: a plain `tasks` that returns it silently, or a value to match on.

### Cancellation

Cooperative: nothing kills a task. A cancelled task's waiting call, and every later one, returns an error at once, so `?` leaves
the function and `defer` runs. There is no hidden unwinding (Texel has no exceptions, and a jump out of C frames would leak).
A task that never waits, or ignores errors, is not stopped, and its block waits for it.

**Decided 3:** `sleep`, which has nothing else to return. Proposed: it returns a `Result`, written `sleep(1)?`, so cancellation
cannot be missed. Alternative: plain `sleep(1)`, and loops ask `cancelled()` themselves.

A deadline belongs to a `tasks` block (spelling later): past it, the block's tasks are cancelled.

### Blocking

Sockets, pipes and timers wait in the event loop (`poll`, `WSAPoll`). What cannot be polled (name resolution, slow C calls) goes
to a small pool of threads with `run_blocking(f)`; without threads it runs in place and stops the other tasks. Ordinary C calls
are never moved silently. A C callback may wait, but the C library under it is then paused in the middle of its work: safe only
if it allows other calls meanwhile.

### Safety

- **A waiting call may change anything another task can reach.** A reference lent across it (`ref`, `var`, a borrowed element,
  a removed retain) must be kept alive as if the callee wrote it. `opt.texel` already summarises "may write anything" for
  indirect calls; the switch is marked the same, and the summary carries it up. So the compiler does work out which calls may
  wait, conservatively, for safety and `@nowait`, never for syntax. **This lands with the first switch, not after it**, and
  every place that borrows without retaining is audited.
- The cycle collector uses reference counts, which include what task stacks hold (to be tested).
- Stack overflow in a task must give today's message: a guard page per stack.

**Decided later (2026-12-27): waits are marked at the call, `await f()`, and there is no `async` on functions.** The compiler works
out which functions wait. **Built** for direct and method calls; the examples above
predate it. A function value that may wait has the type `fn await(...)`; an interface method is written `fn await name`.

Fibers against compiling waiting functions to state machines, measured with today's unoptimized `async fn` transform: a waiting call
costs about 150 ns (it allocates a frame) where on a fiber it is an ordinary call that gcc can inline; 100,000 idle tasks take 56 MB
against 392 MB.

|                                       | Fibers (built)                  | State machines                           |
|---------------------------------------|---------------------------------|------------------------------------------|
| Waiting call                          | ordinary call                   | allocates, unless folded into the caller |
| Memory per idle task                  | about 4 KB                      | about 0.5 KB                             |
| Waiting inside a C callback           | works                           | impossible                               |
| Function values, interfaces, generics | one version                     | the type must say whether it waits       |
| Debugger, stack traces                | normal call chain               | through a generated `switch`             |
| Generated C                           | reads like the source           | hard to read                             |
| WebAssembly                           | needs Asyncify (slower, bigger) | no extra cost                            |
| New processors                        | needs switch code               | wherever C goes                          |
| Recursion in a task                   | limited (256 KB)                | limited by memory                        |
|                                       |
**Fibers are kept for now.** Look again if WASI or very small chips become real targets, or a program needs far more tasks than
4 KB each allows. A rewrite is more work than steps 1 to 3 (not prototyped). To keep it possible: **no waiting inside a callback that
C calls.**

## Why this and not the others

| Choice                       | Rejected                                          | Reason                                                                                                                    |
|------------------------------|---------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------|
| unmarked calls               | `async` + `await` (today, JS, Rust); `await` only | `async` spreads through callers. `await` only would show where data may change, and `@nowait` covers the places that care |
| stack per task               | state machines made by the compiler               | works through function values, interfaces and C callbacks, and alike in the interpreter. Price: per-CPU switch code       |
| one thread per scheduler     | tasks moving between threads (Go)                 | counts stay non-atomic, no data races                                                                                     |
| task blocks                  | loose tasks                                       | the common complaints: forgotten tasks and lost errors                                                                    |
| cooperative cancel by errors | killing or unwinding                              | visible, and `defer` is enough                                                                                            |
| own event loop               | libuv                                             | no dependency, wasm and small targets                                                                                     |

Developer complaints this answers: coloring, orphaned tasks, lost errors, unreadable stack traces. Not answered by tasks:
heavy computation freezes its thread (use threads), and a blocking C call stalls every task (Java calls it pinning).

## The switch, per target

| Target                                                         | Switch                                   | Tasks | Tested (compiled)                                                             |
|----------------------------------------------------------------|------------------------------------------|-------|-------------------------------------------------------------------------------|
| x86-64, x86, aarch64, ARM, riscv64 on Unix (Linux, macOS, BSD) | a few lines of assembly each             | yes   | Linux (QEMU for 32-bit ARM, RISC-V); 64-bit ARM Linux and Apple Silicon in CI |
| Windows                                                        | the system's fiber functions             | yes   | Wine, x86-64 and x86                                                          |
| other Unix processors                                          | `ucontext` (slower)                      | yes   | on x86-64 only                                                                |
| wasm, emscripten (page or node)                                | emscripten fibers (Asyncify)             | yes   | node                                                                          |
| wasm, WASI                                                     | Asyncify through `wasm-opt`, not written | no    | -                                                                             |
| microcontrollers (Cortex-M, RP2040)                            | assembly, not written                    | no    | -                                                                             |

Threads work wherever `std/thread` does; on wasm they need `-pthread` and a cross-origin isolated page. Where there is no switch,
tasks are a compile error: a loss against today's `async`, whose state machines are plain C.

**wasm.** When every task waits, the main fiber sleeps through emscripten, which gives the browser its event loop back (to be
tested in a page). Costs, paid only by programs that use tasks: on a small test, calls through function pointers 45% slower and
the file twice the size; about 1 µs a switch at 20 frames deep, growing with depth. A JSPI build did not run under node 24.
Threads in wasm need `SharedArrayBuffer`; without it `spawn_thread` runs its work at once, as now.

## Per backend

- **Compiled and JIT:** the runtime's switch and a scheduler. Sanitizers and Valgrind need to be told about stacks.
- **Interpreter:** each task runs on a fiber of the interpreter's own, and what the interpreter keeps per stack of calls
  (variables, frames, depth, strings being built, where an abort returns to) is exchanged at every switch; a test without that
  **silently corrupted** values. A runtime error in a task is caught on its stack and raised again on the main one, as a jump
  cannot cross stacks. Each task reserves 8 MB of C stack and 1 MB of variables; about 20 KB of real memory per task, and 10,000
  sleeping tasks ran in 7 s (compiled: under 2 s).

## Memory and speed (measured, x86-64 Linux)

|                            | 100,000 parked | 2,000,000 resumes |
|----------------------------|----------------|-------------------|
| Texel tasks today          | 56 MB          | 0.9 s             |
| minimal assembly switch    | 392 MB         | 0.04 s            |
| C `ucontext`, 64 KB stacks | 496 MB         | 1.9 s             |

About 4 KB of real memory per task. Address space is reserved per stack and used as touched. A guard page makes two mappings per
task, and Linux often allows 65,530 per process: beyond about 30,000 tasks, guards must be shared or the limit raised. In wasm
each task took 48 KB (32 KB stack, 16 KB for Asyncify).

## Threads

Unchanged: nothing shared, one scheduler per thread, messages between them. Waiting on a thread or mailbox from a task suspends
only that task.

| Way to hand over data | For                                | How it stays safe                                                 | Without threads |
|-----------------------|------------------------------------|-------------------------------------------------------------------|-----------------|
| copy (today)          | small messages                     | nothing shared                                                    | same            |
| **move**              | a big buffer or structure          | checked when run: nothing else refers to it, or the program stops | same            |
| **parallel loop**     | one job split over cores, in place | the parent waits; the compiler checks the body                    | runs in order   |

- **Move** costs one comparison for an array of plain data (is its count 1?). For a graph of objects it means a walk that may
  cost as much as copying: measure before building that part.
- **Parallel loop**, first version: the body reads arrays and plain values from outside, writes only `out[i]` or its own locals,
  never creates, keeps or releases a counted object from before the loop, and no array is written and read at another index.
- Threads are pooled and reused.

Ideas, not code, come from Goose's notes (`child_threads.md`, `coroutines.md`): copying is what hurts on big data (their 128 MB
test: 151 ms on one core, 418 ms through queues, 50 ms in place on 8 cores), children may read what a waiting parent holds, and
each iteration owning its part makes writes safe. Our measurements are in `bench/threads/` and `GOOSE_IDEAS.md`.

Known bug to fix on the way: where a worker runs at once, it shares the starter's globals (`DESIGN.md`).

## Build order

Each step is tested on every target it claims before the next.

1. Switch, scheduler, `spawn`, `wait` and the safety analysis: compiled, JIT, Windows, wasm.
2. The interpreter.
3. `tasks`, cancellation, `@nowait`. **Built.** `@nowait` is for functions and methods only: the block form is not. Deadlines are
   not built (`t.cancel()` is).
4. Move `std/repl` and channels over; remove `async fn` and `std/async`. **Built.**
5. Event loop and sockets (`for chunk in conn`, chunks are `str`), then child processes, then streams.
6. Threads: move, pool, parallel loop, `run_blocking`.

## Other libraries looked at (2026-12-27)

Measurements in `bench/coro/README.md`.

- **Our switch is as fast as the best** (11 ns, level with libaco at its fastest). **Creating a task is our weak point:** 13 µs, as
  each one mapped and unmapped its stack. **Now finished stacks are kept** (128 per thread) and reused: a `spawn` and `wait` costs
  about 0.5 µs compiled.
- **minicoro** (public domain or MIT-0): switches for x86, ARM, RISC-V, Windows, wasm and a `ucontext` fallback. **Its register
  lists were used** to check ours for 32-bit x86, 32- and 64-bit ARM and 64-bit RISC-V; Valgrind and ThreadSanitizer hooks and the
  `ucontext` fallback follow it too. Our allocator and guard pages stay: its default uses 46 KB per task and has no guard page.
  Its x86 and RISC-V lineage is LuaCoco (MIT, Mike Pall), credited in `rt.h`. Under TinyCC it falls back to `ucontext`, 40 times
  slower, so ours stays for the JIT.
- **libaco** (Apache-2.0): x86 only, and TinyCC cannot assemble it. Its shared stack halves the memory of shallow tasks, but moves a
  task's stack away while it waits, so a pointer into it (from a C library, a worker thread or a lent value) goes stale. **Not
  used.** It also saves the floating-point control words at each switch, which we do not: only C code that changes the rounding
  mode inside a task could tell.
- **async.h, asyncc:** stackless macros that keep no local variables and cannot wait inside a nested call. Not our model.
- **async** (eerimoq) is a callback event loop, and **async-fibers** a fiber runtime with `epoll`/`kqueue`, channels and a stack
  pool: both worth reading for step 5.

**Shadow stacks (x86 CET):** a compiler run with `-fcf-protection=full` (Ubuntu's default) marks a program as fit for them, while
our switch does not exchange them. `texelc` now builds programs with tasks with `-fcf-protection=none`; a program compiled by hand
stops with a message if shadow stacks are on. Not tested on hardware that has them.

**Where tasks run** (`tools/check-arch.sh`): run and correct on 32- and 64-bit x86 Linux and Windows, 32-bit ARM (ARM and Thumb),
64-bit ARM and RISC-V Linux (QEMU), and WebAssembly (node). GitHub CI runs them on real 64-bit ARM Linux and Apple Silicon Macs.
Built but never run: Intel Macs, 64-bit ARM Windows. Other Unix
processors fall back to `ucontext` (tried on x86-64 with `-DTX_FIB_UCONTEXT`). Valgrind without its headers installed needs
`--max-stackframe=100000` for programs with tasks in threads. WASI and microcontrollers have no tasks yet.

## Known limits of what is built

- In wasm, text that a C `printf` left without a newline is lost when tasks switch. Texel's `print` writes whole lines.
- `spawn_thread` takes a plain `fn`: a thread that waits goes through `task.run`.
- A worker may `spawn`: its thread waits for those tasks, as `main` does. Without threads (interpreter, `--jit`, WebAssembly) such a
  worker cannot be started from inside a task, and the program stops saying so.
- The REPL refuses `spawn`: a session has no end at which to wait for the tasks.
- In the interpreter, overflowing the main stack of a program that imports C may still end in a bare crash (libclang replaces the
  crash handler; it is put back once a task exists).
- `std/task` keeps a task's scheduling in Texel maps: switching costs more than the switch itself (not measured yet).

## Not checked

The browser itself, shadow stack hardware, ThreadSanitizer with gcc, the interpreter on other
processors or on Windows.

## Handing data to a thread without copying (agreed 2026-12-28; `move` of plain arrays built)

**Built:** `spawn_thread(f, move(a))` and `box.send(move(a))` for an array of plain values. `a` and every other name for that
array are left empty: reading an element or adding one stops the program with "use of moved data", `a.len` is 0. `move` is a
word only in those two places, and not at all in a program that declares its own `move` function.

Using the moved variable again does not compile, until it gets a new value. The check follows each function's flow
(`check_moved_uses`); it knows names, not aliases, which are caught when the program runs.

`move` of a struct, object or container hands over the plain arrays inside it and copies the rest (the copy functions
`sendable_copy` already generates, with arrays taken instead of duplicated).

**Objects themselves are not handed over, on purpose** (2026-12-29). The plan was to check that nothing else refers to
them and pass the same pointers on. That is not safe: many references are never counted (a function's parameters, short
loans, pairs the optimizer removes), so a count of one does not mean one holder. Handing objects over would need the
compiler to prove the borrowing, not the runtime to count it.

**Not built yet:** pools; `freeze`.

Copying stays the default. To revisit once it has been used.

```
let t = spawn_thread(blur, move(pixels))   # handed over
let words = freeze(load_dictionary())      # read-only, shared by any number of threads
fn search(words: frozen array[str]): int
```

`move(x)`:
- Using the moved variable again is a compile error until it gets a new value.
- A plain array of numbers, or a pool: the move goes through. A later access through another reference stops the program
  (the old array is left empty and marked, so `push` needs a small check; a pool renumbers its slots and the handles inside
  itself and the message, one pass, so old handles are stale).
- A class object, or a container holding objects: `move` itself stops the program if something else still refers to any of
  it. Stopping at the later access would need a test on every field read.

`freeze(x)`: makes the same "nothing else refers to it" check; writing to a frozen value is a compile error; the type is
written `frozen T`. Frozen data needs thread-safe reference counts, a test on every count update: measure that first.

## `parallel for` (built 2026-12-29)

Spelled as agreed: a marked loop, with `threads` and `chunk` as options and `unsafe` to lift the write rules. It is
`parallel_run__(lo, hi, threads, chunk, body)` (prelude) calling `tx_parallel` (runtime/rt.h), and `check_parallel`
(selfhost/nogc.texel) checks the lowered body and what it calls. Its workers are
started once and sleep between loops (40,000 short loops: 6.4 s with threads per loop, 0.38 s with the pool); one loop at a
time uses them, a nested or concurrent one runs on its caller. Valgrind lists the sleeping workers' stacks as "possibly
lost", as for any pool. `parallel sum` (built) is written as texel around a `parallel for`, one slot per piece, so it has the same checks.

## Measured before building the rest (2026-12-29)

- **Copying objects is where the time goes.** `spawn_thread` copying 1,000,000 small objects took about 360 ms against
  13 ms for one pass over them. `move` cannot remove that (see above).
- **`freeze` must cost nothing to programs that do not use it.** A test for "is this frozen, count atomically" in every
  retain and release added about 1% instructions to binary_trees and lexer, but 22-26% to hashmap. Compile it in only for
  programs that call `freeze` (as `TX_THREADS` is).

## Pools cannot simply be handed over (found 2026-12-29)

The agreed `move(pool)` renumbered the slots in place. That does not work as pools are built: their storage is per type and
**per thread** (it lives in that thread's globals, released when the thread ends). A moved pool would use memory the sending
thread owns and will free. Sending a pool is a compile error today. To allow it, either (a) copy the nodes into the
receiver's storage and remove the originals, translating every handle in the message, or (b) keep pool storage for the
whole process, never freed, so blocks can change owner. Neither is free of cost; not decided.

`freeze`, as described above, also relied on checking that nothing else refers to the value. That check is not reliable (see
"Objects themselves are not handed over"), so it has to copy once instead.
