# texel: design notes

Working name. Status: pre-implementation. Decisions below come from the design
discussion of December 2026; change them freely, but change them here.

## Goals

- Simple, high-level; Lua/Crystal/Nim-like syntax. Object-oriented with mutable
  data. Not a Lisp, not functional- or immutable-first.
- Fast: compile to C and let gcc/clang (or `zig cc`) optimize.
- Strong C interop: import headers, don't hand-declare. Portable stdlib.
- Code is data: macros receive and build AST; DSLs are easy.
- Small core. The stdlib is written in the language and built with macros.
- Both a compiler (to C) and an interpreter/REPL, from one shared front end.
- Glass box: no hidden machinery. Show the generated C, type layouts per target,
  inserted checks; rustc-quality diagnostics.

## Decided

- **Target: C only.** Not LLVM, Rust or JS source. C++ later, first through
  `extern "C"` wrappers; keep Clang as a library for reading headers.
- **Static types with inference.**
- **Own types are fixed-width and fully defined** (overflow included).
  Platform-dependent C types (`long`, `char`, `size_t`) live only in a `c` namespace.
- **No translating other languages' code.** Read only declarations (C headers).
- **Reach other languages through the C ABI** plus a generated header; generate
  thin shims where needed (e.g. a Node addon) from the same interface description.
- **Macros:** one uniform AST node shape, quote/unquote, a printer that
  round-trips AST to source, scoped imports (no ambient macros), an `expand` tool.
- **Architecture:** parse -> macros -> types -> typed core IR -> backends
  (C printer, interpreter). One runtime shared by both. The interpreter keeps
  values in C memory layout. The same test corpus runs on both; any feature
  is done only when both pass.
- **Interpreter C interop:** libffi for calls by signature; headers parsed at
  dev time and cached (declarations + versioned soname in the lockfile); macros
  and `static inline` functions get compiled shims, cached by hash.
- **Memory: three tiers, chosen per type, never per project.** `class` =
  reference type, automatically reference counted (cycle collection later).
  `struct` = value type, copied/moved, deterministic destructors, no heap by itself.
  Raw = `T*`, `alloc`/`free`, arenas, pointer arithmetic, only in `unsafe`.
  Managed and manual code coexist in one file (as in Nim).
- **`@nogc` is a compiler-checked property, not a mode.** A function (or a whole
  file) marked `@nogc` is rejected if it creates, copies or drops a `class` reference
  or calls a non-`@nogc` function. Gives manual-memory speed and embedded/interrupt
  safety without C. Rule for raw memory: it is never scanned or owned; storing a
  class reference in it needs an explicit unsafe `retain`/`release`.
- **Naive reference counting first** (retain/release at every copy); move and
  last-use elision comes later. Counts are non-atomic and stay so: threads share nothing (see Concurrency).
- **Bootstrap compiler in Nim, runtime in C** (one `rt.h`/`rt.c`). Self-host
  as early as the IR allows, then ship the compiler as generated C.
- **Syntax (from review of the examples):** indentation-based blocks; everything is
  an expression with a defined value; errors are values (`Result`, postfix `?`,
  `??`, `match` with `|` arms), no exceptions; `|>` pipes; `#{}` interpolation.
- **No implicit conversions** (the JavaScript trap): no string/number mixing, no
  mixed-width arithmetic without `as`, different types never compare equal.
- **C is the reference for behavior.** Where C defines the result, texel does the
  same: unsigned arithmetic wraps, `/` and `%` truncate toward zero, arithmetic right
  shift on signed values, `true` is 1 and `false` is 0. Where C is undefined, texel
  aborts with file:line, in every build mode (never "abort in debug, wrap in release"):
  signed overflow, shift >= width, divide by zero, out-of-bounds, NULL dereference in
  safe code. `+%` wraps a signed value explicitly. (Unsigned wrapping confirmed: no
  silent protection. Open: spelling of an opt-in *checked* operator for unsigned, see below.)
- **Conditions work as in C:** `bool`, integers (0 is false), floats and pointers or
  `T?` (NULL is false) can be tested. Strings and arrays cannot (C has no such values;
  "empty is false" is the JavaScript/Python trap). Assignment is not a value, so
  `if (x = 5)` is an error.
- **C spellings for operators:** `&&` `||` `!` (no `and`/`or`/`not`: `not`'s Python
  precedence would clash with `!`), `else if`, and C's bitwise `& | ^ ~ << >>`.
  Precedence is C's, exactly. Mixing operators whose C precedence surprises people
  (`x & 1 == 0`, `a << b + c`, `a && b || c`: roughly gcc's `-Wparentheses` set) is an
  error until parenthesized. So a program that compiles means what the same text means in C.
- **Text (proposal):** `str` is UTF-8 bytes with a length, like C's `char*`; its length
  is the byte count (as `strlen`), and iteration by `rune` is explicit. `'a'` is a `char` (an unsigned byte) and
  `U'é'` is C11's spelling for a code point, a `rune` (32-bit); both print as the character, convert with `as`, and a literal takes the
  integer type its context wants (`s[i] == 'a'` with a `u8`). `c"..."` is a C string.
- **Failure and conditional operators:** postfix `?` propagates an error (C's
  `if (rc != 0) return rc;`). `a ? b : c` is C's ternary (it replaces an inline
  `if..then..else`). `a ?: b` is GNU's elvis, defined here: `a` if it is true, else `b`,
  `a` evaluated once. `a ?? b` is null/error coalescing: `a`'s value unless it is NULL or
  an error, else `b`; `b` is evaluated only then. The two differ on `0`: `0 ?: 5` is 5,
  `0 ?? 5` is 0 (JavaScript's `||` and `??` split). `??` binds below `||`, above `?:`;
  mixing it with `&&`/`||` needs parentheses. The ternary and postfix `?` are ambiguous
  (`f()? - 1` vs `c ? -1 : 2`): proposal, postfix `?` must touch its operand and the
  ternary `?` is surrounded by spaces, else `try expr`.
- **Checked arithmetic:** C23's own `ckd_add`, `ckd_sub`, `ckd_mul` (`<stdckdint.h>`):
  `bool ckd_add(T *r, a, b)` stores the wrapped result and returns true on overflow.
  `+%`, `-%`, `*%` wrap explicitly (needed for signed types, where `+` aborts; the same
  as `+` on unsigned). No `@checked` mode: it would give `+` two meanings. `alloc(T, n)`
  checks `n * size` itself.
- **Generated C is ISO C (baseline C11), never GNU-only.** GNU/Clang extensions are used
  only behind feature macros in `rt.h`, with a portable fallback, so output builds with any
  C compiler. Tested: portable checked add/sub/mul for `int64_t` and `uint64_t` matched
  GCC's `__builtin_*_overflow` on 20M random and edge-case inputs, and compiles clean
  under `-std=c11 -pedantic-errors` on gcc and clang. Candidates worth gating: overflow
  built-ins, `__attribute__((cleanup))` for `defer`, `__builtin_expect`, `typeof`
  (standard in C23), computed goto for the interpreter.
- **Declarations and pointers (decided):** `name: T` (not C's `T name`, for readability
  and so the parser never needs to know what is a type); pointers are C's `T*`, `&x`,
  `*p`, `p->x`; casts are `x as T`, not `(T)x` (same reason).
- **Type names (decided; changed 2026-12-24):** generated C uses `<stdint.h>` names everywhere. In source and in every message the
  short names are canonical (`i8 i16 i32 i64 u8 u16 u32 u64 usize isize f32 f64`, like Zig and Rust); C's spellings (`uint8_t`,
  `int32_t`, `size_t`, `double`, `float`) are still accepted and are the same types. `int` is the pointer-sized signed
  integer (`ptrdiff_t`; `isize` is another spelling), as in Go and Nim, and lengths are `int` (changed 2026-12-28: with
  unsigned lengths `a.len - 1` wrapped on an empty array). C's `int` is `c.int`; `i32` is the 32-bit type. `long`, `char`, `wchar_t` (platform-dependent) exist only as
  `c.long`, `c.char`, ... **Why (decided, December 2026, after surveying how Lua, LuaJIT, Revo, Nim, Rust, Zig, Go,
  Swift, .NET, Java, Julia, Odin and Python handle it):** the layout and the generated code match C exactly, but C's *rules* are
  not copied. `int64_t` is `long` on Linux and `long long` on Windows and macOS, `long` is 32 or 64 bits, `char` is signed or
  unsigned: if texel took C's typedef rules, the same code would type-check on one target and not on another, and overflow checks
  would fire at different values. So there are three rings: everyday types (fixed size, same everywhere, one C type each), raw
  control (pointers, `unsafe`, `+%`), and C's platform-dependent types as separate types, mostly inferred and converted with an
  explicit `as`. `char` is *always unsigned* (C's `char` is `c.char`), `rune` is a 32-bit code point; both print as characters.
  Languages that alias their C types to fixed-width ones (Rust, Swift, Nim, Julia, Odin) have the target-dependent type error;
  languages with separate types (Zig, Go, Haskell, .NET) pay a cast at the boundary. Texel takes the second for the types that
  differ and the first for the ones that do not (see the next bullet's `c.int`). Not done: `s[i]` and `for ch in text` still give
  `u8`; `char` there is possible now that the Nim compiler is gone.
- **Block syntax:** indentation stays for now. `end` has real but not decisive benefits
  (multi-clause macros, trivial printer, REPL, closures in parentheses), and the choice
  is surface-only: the AST is identical, so a script can convert the examples. Parser
  spike result (December 2026): all nine examples parse and round-trip with indentation;
  the closure inside call parentheses needed about 25 lines (see docs/AST.md, Layout).
  Indentation stays. Still open: user-defined continuation clauses for block macros.
- **C-style literals:** `NULL` (not `nil`); `0x1F` hex; leading `0` octal (`0644`;
  `08` and `09` are errors, as in C); `0b101` binary; suffixes `u`
  (unsigned), `ll` (`int64_t`), `ull`, `f` (`float`) as in C, no `l`/`ul` (platform-
  dependent), other widths with `as`; `'a'` characters (a `char`, an unsigned byte, ASCII);
  C escapes in strings and chars (`\n`, `\x41`, `\0`).
  A literal's type never depends on its magnitude (unlike C's `2147483648`).
- **One binary does everything** (as Revo does): compile, run, repl, fmt, lsp, test, doc.
  Macro expansions must be visible to the LSP from day one.
- **Sanitizers** are a built-in test command that fails loudly if the tool is missing.
- **Distribution:** ship the self-hosted compiler as generated C so any C
  compiler can bootstrap it (as Nim does).

## Open

1. Scoped arenas (`with arena: ...`) as a later tier? (Cycles are decided: weak references plus a trial-deletion cycle collector, 2026-12-23, see CYCLES.md.)
2. Macro execution: compile each macro and run it, or interpreter first.
   Macros defined and used in one file.
3. Surface syntax: see `docs/examples/` (drafts) and its README for the list.
   Error handling (`Result` + `try`, no exceptions?) is part of it.
4. Concurrency: see "Concurrency (design)" below; decisions D1 to D4 are open.
5. How much of the "capabilities" idea (stdlib tiers per platform) to adopt.
6. Name and file extension (`.tx`/`.txl` are taken).

## Concurrency (design, 2026-12-21; nothing of it is built yet)

**What we want:** the same program behaves the same compiled, interpreted and jitted, on every C target. Concurrency (many
things in flight on one thread) works everywhere. Parallelism (two things running at once) is a capability that some
targets do not have, and the compiler says so instead of failing late. Reference counts stay non-atomic, so nothing
counted is ever touched by two threads. Nothing is hidden: a function that can suspend says so in its signature.

### What we measured and read first

1. **A coroutine is plain texel.** I wrote by hand what the compiler would generate for two `async fn`s (a frame class with a
   `state` field and every local that lives across a suspension, plus a `resume` function with an `if` chain on `state`), a
   scheduler and a channel, all as ordinary texel (`Chan[T]`, `Sched`, `Task`). The same file gave the same output compiled
   (with sanitizers and the leak check), interpreted and jitted, with **no compiler change**. A task parked forever on a
   channel nobody feeds is freed with the scheduler, no leak. (The leak check first said 25 objects leaked: `Map.remove`
   kept the removed value alive until the next `grow`, which kept a whole scheduler-frame cycle alive. Fixed in the
   prelude, with a test. A frame that holds its scheduler strongly is still a cycle; the real scheduler is per thread and
   frames will not hold it.) So the lowering can run before the backends and they need
   nothing new. Speed, 3,000,000 messages (6,000,004 resumes): compiled `-O2` 0.89 s, TinyCC 2.9 s, interpreter 410 s.
   The interpreter number is linear (10,000 messages 1.3 s, 80,000 10.5 s) and comes from `Map` and `Chan` being
   interpreted library code (about 65 microseconds per resume, a few hundred IR operations), not from the coroutines; a
   host-implemented `Map` would shrink it. The compiled figure includes a `Map` lookup per resume. A bare C state
   machine resumed in 2.3 ns when I measured it earlier.
2. **Raw `pthread`s crash today.** Two threads that only build strings with `"#{...}"` through C interop segfault 6 runs
   out of 6: the runtime keeps its string-building stack, its deferred-free queue and its leak counter in process-wide
   `static`s (`tx_sinks`, `tx_pending`, `tx_live`, ...). With `_Thread_local` on those and an atomic leak counter the same
   program gave identical, correct results 5 runs out of 5. The sanitizer then reported 192 bytes leaked per thread: the
   per-thread buffers need a cleanup when the thread ends.
3. **Portability, run here.** `_Thread_local` and `<stdatomic.h>` work in gcc, clang and mingw-w64. **`<threads.h>` does not
   exist in mingw-w64**, so the runtime needs a small shim: pthreads on POSIX, Win32 threads on Windows (macOS has no
   `threads.h` either, from memory). A dynamically linked mingw program that uses threads needs `libwinpthread-1.dll`
   next to it (link with `-static`). **TinyCC cannot run thread-local code in memory** ("thread-local storage not supported
   with -run"), though it accepts `stdatomic.h`, `pthread.h` and `threads.h`. So the JIT has no `threads` capability.
4. **The web, from search results (the official pages were not read in full).** Zig 0.16's `std.Io` separates `async`
   (work that is independent, with no promise it runs in parallel) from `concurrent` (fails if parallelism is not
   available). Emscripten fibers are built on Asyncify and need `-s ASYNCIFY`. JSPI (the browser's own stack switching)
   has a new API since Chrome 126. WebAssembly threads need `SharedArrayBuffer`, which needs the page to be cross-origin
   isolated (COOP and COEP headers).
5. **Nim's transformation of closure iterators is 1,678 lines**, and a good part of it is `try`/`except`/`finally`.
   texel has no exceptions, and its IR has 11 statement kinds (`var`, assign, `if`, `while`, range-`for`, `break`,
   `continue`, `return`, expression, release, block), so ours should be a good deal smaller. I have not written it.

### The model, in layers

**C0. Per-thread runtime state** (prerequisite). The runtime's globals become thread-local, behind one macro
(`TX_TLS`, empty under TinyCC), the leak counter becomes atomic, and a thread-exit hook frees per-thread buffers.
Top-level `var`s are **per thread**: each thread gets its own copy, set by `__init_globals` when it starts, so nothing is
shared by accident. The thread shim is `pthread` or Win32 under `TX_HAVE_THREADS`.

**C1. Resumable functions** (stackless coroutines, the base of everything else).
- `gen fn f(args): T` with `yield v`; used as `for x in f(args)` or with `.next(): T?`.
- `async fn f(args): T` with `await t`. Calling an async function builds its frame and returns a `Task[T]` (a class) **without
  running it**. `await` runs it, `spawn` hands it to the scheduler. An async function is therefore an ordinary function that
  returns a `Task`, so **no new function types are needed**: `fn(int): Task[str]` is how you pass one around. The only
  visible colour is that `await` is allowed only inside `async fn`.
- The checker lowers each one to an ordinary frame class and a `resume` function (the shape in measurement 1), before any
  backend sees it. Backends, the interpreter, the JIT, the debugger and the REPL need no change.
- Every local of the function lives in the frame (shrinking that is an optimisation for later). Slots start zeroed and a
  scope end releases and clears its slot, so **dropping a suspended task at any state releases exactly what is live**. That
  is also how cancellation works: it is a drop, and there is nothing like `finally` to run.
- `await` must be a statement of its own. The checker hoists an `await` out of any expression into a temporary, in
  evaluation order, as it already does for calls. This matters most for `"#{await f()}"`: the string being built sits on
  the runtime's sink stack, and suspending in the middle would mix it with other tasks' output.
- Compile errors with a hint, not surprises: an async function cannot take `var` or `ref` parameters (they point into a
  caller's stack frame that may be gone when it resumes), cannot be `@nogc` (frames are counted objects), and cannot be
  passed as a C `fnptr`. A pointer to a local held across an `await` is the same hole as any dangling pointer in `unsafe`.
  `own[T]` values can live in frames (they move).

**C2. Tasks, scheduler, channels, timers** (library code in `std/`, written in texel, as in the spike).
`spawn`, `run`, `sleep(ms)`, `Chan[T]`, `select` and a structured scope (`scope s` ... `s.spawn(t)` ...: the scope ends
only when all its tasks have, an error is a value inside `Task[Result[...]]`). One scheduler per thread. Event sources
(timers; readiness of files and sockets through `poll`/`epoll`/`kqueue`/IOCP over C interop; the browser's event loop)
plug into it. Because tasks are stackless and the scheduler is plain code, **concurrency exists on every target**, so
unlike Zig there is no `concurrent` capability for tasks; the capability is only `threads`.

**C3. Threads as isolated workers.**
- `spawn_thread(f, arg): Thread[T]` where `f` is a capture-free function pointer `fnptr(A): T` (decision D5 below); `join()` gives the
  result. Nothing is shared, so counts stay non-atomic.
- A value may cross a thread boundary if it is **sendable**, decided structurally from its type, with no annotation:
  numbers, bools, `str` (copied), enums, structs, tuples, arrays and maps of sendable things, `own[T]` of a sendable `T`
  (moved, not copied), and classes whose fields are all sendable (deep copy; a graph with cycles keeps its shape). Not
  sendable: `weak`, raw pointers, `fnptr`, a closure that captures something not sendable, a `Task` mid-flight. The error
  names the offending field. This is the same semantics as JavaScript's structured clone, which Web Workers use, so the
  rule is the same on native threads and in the browser.
- Only `arg` and the result cross the boundary, so there are no closure environments to clone. (A capturing closure would work only
  if the compiler cloned every captured value by the closure's type; the `fnptr` form gets the same power from a struct argument.)
- Cross-thread channels (`send` clones or moves, `recv` waits or `await`s) wake the receiving thread's scheduler.
  `run_blocking(f)` runs a blocking C call (`sqlite3_exec`, `read`) on a worker pool and gives back a `Task`.
- The built-in tag **`threads`** is true where the target can start threads (native POSIX and Windows, wasm built with
  isolation, not bare metal, not the JIT). `@threads` and `@!threads` select code per target, like any tag.

**C4 and later.** `shared[T]`: frozen data with atomic counts for zero-copy sharing; atomics, mutexes and condition
variables in the `unsafe` tier; `parallel_for` over disjoint `own` slices. Not designed further.

### Interpreter and JIT

The interpreter has global state of its own, so true threads would need one machine per thread, which is a big change to
`vm.texel`. **Where there are no threads, `spawn_thread` runs the worker to the end at once** (built). This is simpler than the
"scheduled tasks" first proposed here, which cannot work for an ordinary function: it cannot be paused in the middle of a `recv`
without fibers. The result is the same whenever the worker does not wait for something the starter does later, because nothing is
shared. A worker that does (a `recv` on a mailbox that nobody has filled and nobody has closed) stops with a "deadlock" message,
and such a program needs real threads (`# needs: threads` in the tests). No parallelism is seen. Programs in the test corpus must
not depend on the order of messages from different senders.

### What this does not do

- **No stackful fibers** (Crystal, Go, Lua coroutines). They would remove colouring, but they need hand-written context
  switches per CPU, Asyncify or JSPI on wasm, and host fibers for the interpreter, so they could not behave the same on all
  backends for free. If colouring turns out to hurt, a native-only fiber layer could sit on the same scheduler interface
  later.
- No shared mutable objects between threads, no `Mutex[T]` in safe code. That is the price of non-atomic counts.
- No preemption inside a task: a task that never `await`s never lets another run.

### Order of work, each step checked on every backend

1. C0: thread-local runtime state, the thread shim, the exit hook, a two-thread test (the one in measurement 2), a
   ThreadSanitizer configuration in the test matrix.
2. C1 with generators first (they exercise the lowering without a scheduler), then `async`/`await`.
3. C2 in `std/`, with the spike as its first test.
4. C3, then event sources and the browser, then C4.

### Decisions (2026-12-21: all four taken as recommended)

- **D1 (model):** stackless `async`/`await` with a visible colour. Not stackful fibers.
- **D2 (where to build): decided, the Nim compiler is frozen for new features.** Every new language feature is currently needed in two compilers, Nim and texel, and in two
  checkers, backends and interpreters. I recommend **freezing the Nim compiler for new features** (bug fixes only) and
  building concurrency only in `texelc`, tested by running its three backends against each other, with the Nim-versus-texel
  comparison left on the existing corpus. Doubling the work for the lowering pass is the main cost this would avoid.
- **D3 (interpreter threads):** workers run as scheduled tasks in the interpreter, not one machine per thread.
- **D5 (thread entry, 2026-12-21):** `spawn_thread(f, arg)` with a capture-free `fnptr` and one argument, not a capturing closure. Fibers
  and capturing closures stay possible later (fibers as a native-only layer on the scheduler interface).
- *(Concurrency below this note was replaced: see `CONCURRENCY.md`. `async fn` and `std/async` no longer exist.)*
- **D4 (names):** `gen fn`/`yield`, `async fn`/`await`, `spawn`, `scope`, `Chan`, and `spawn_thread` (a plain function, no namespace).

### Built so far

- **C0, the runtime:** `runtime/rt.h` under `-DTX_THREADS` keeps its string-building stack, deferred-free queue and panic flag per thread (`TX_TLS`),
  counts objects in an atomic, and frees a thread's buffers when it ends (a pthread key on POSIX, a fiber-local-storage callback on Windows).
  Without `TX_THREADS` nothing is thread-local, so ordinary programs pay nothing and Windows programs need no DLL. TinyCC refuses `TX_THREADS` with
  a clear error. Checked by `tests/rt_threads.c` through `tests/threads.sh` (gcc and clang with address and undefined sanitizers, clang with the thread
  sanitizer, mingw under wine, the TinyCC refusal) and by `tests/programs/threads_raw.texel` (four pthreads through C interop). gcc's thread
  sanitizer is not installed here.
- `Map.remove` releases the removed key and value at once (`tests/programs/map_remove_releases.texel`).
- **C1, generators (texelc only, per D2):** `gen fn f(...): T` and `yield v`. The checker (`lower_gen` in `selfhost/check.texel`) checks the
  body as a void function in which `yield v` emits a marker `__yield(some(v))`, then hands the IR to `selfhost/coro.texel`, which makes
  the frame class (`f__Frame`: `tx_state`, the parameters, then one slot per local of the flattened part), the function
  `f__resume(tx_f): Option[T]` (a `while true` dispatcher over `tx_state`), and `f` itself, which builds the frame and wraps
  `f__resume` in the closure a prelude `Gen[T]` calls. The IR got no new statement or expression kinds; the only backend change
  is that a `Null` of a non-pointer type is its zero value (the C backend; the interpreter already did that). A statement with no
  `yield` inside stays native code; `if`, `while`, range-`for` and blocks that contain one are flattened into states, `break`
  and `continue` that leave the flattened part become jumps, and a scope-end release of a slot also clears it, so the frame's own
  drop never releases twice. `for x in g` over a `Gen` is desugared in `gen_for`. Tests: `tests/texelc/gen_*.texel` (compiled
  with sanitizers and the leak check, interpreted, jitted) and `tests/texelc/error_*.texel`. Not done: generator methods, generic
  generators and `@export`/`@nogc` on a generator.
- **C1, `async fn` / `await` (texelc only):** the same pass, with the roles reversed. An `async fn f(...): T` is a coroutine whose
  `f__resume` returns `Option[T]`: `some(v)` when it has finished (every `return v`), `none` when it is waiting. `f` itself builds the
  frame and a prelude `Task[T]` around the same kind of step closure; `Task.poll()` runs one step until it has finished (the result is
  kept in `res`, so polling a finished task is cheap and repeatable). `await e` is lowered in the checker (`NodeKind.Await` in
  `expr_raw0`): the task is parked in a hidden local, a marker statement `__await(task)` is emitted at that point (so the statements of
  the surrounding expression stay in evaluation order, and `"#{await f()}"` awaits before the string is begun), and the expression
  becomes `task.value()`. `coro.texel` turns each marker into a state that polls and, if the task is not finished, stores its own
  state and returns `none`. Dropping a suspended generator or task: the checker puts a `__cancel` block before every `yield`/`await`
  with the releases it would emit for `return` at that point (without `defer` bodies); `coro.texel` makes them the frame's
  `drop` hook, which also releases the copies of the parameters and then clears every counted slot (a slot can still hold a
  reference that was moved elsewhere, so the automatic release of fields that follows a hook must find nothing). `Unit`, `Task`, `Gen`
  are prelude code. Tests: `tests/texelc/async_*.texel`, `coro_drop_everywhere.texel` (drops after every number of steps, under the
  sanitizers and the leak check).
- **C2, first cut (`std/async.texel`, `std/time.texel`, plain texel, texelc only):** a per-thread `Sched` (a top-level `var`) of
  type-erased top-level tasks (`Runner`: a closure that polls one task), a ready queue, timers sorted by deadline, `spawn`, `run`,
  `run_all`, `step`, and the leaf tasks `yield_now`, `sleep(ms)` and `Chan[T].recv()`. A leaf that is polled and cannot finish registers
  `current_task()` (the top-level task being polled, set by the scheduler) with whoever will call `wake(id)`: a channel's waiting list or the
  timer list. Waiters are ids, not task references, so a channel never keeps a task alive and there are no reference cycles. An
  `await` that polls a spawned task from another task works because polling a finished task is cheap and repeatable. Test:
  `tests/texelc/async_sched.texel` (a producer and consumer over a channel, sleepers that finish in the order of their times, join).
  Shortcuts: `sleep_ms` spins on `timespec_get` because C11 has no portable sleep (`usleep`/`nanosleep` are hidden by `-std=c11` and
  need a runtime function); `select`, `scope`, bounded channels and generic `async fn`s (so no `join_all[T]`) are not there. Next:
- **C3, isolated worker threads (`std/thread.texel`, texelc only):**
  - **API:** `spawn_thread(f, arg)` gives a `Thread[T]`; `join()` waits and gives a copy of the result; a thread dropped without `join` is
    waited for. The argument is copied *before* the thread starts (`sendable_copy`), so the worker owns everything it touches.
  - **Sendable types (built):** numbers, bool, `str`, plain enums, enums with payloads (`Option`, `Result`, your own), classes, and arrays
    and structs of those, nested. Anything else is a compile error that names the reason (pointers, functions, `weak`, `own`, C structs,
    classes in an inheritance hierarchy or interfaces). An enum is copied by a `match` that takes each variant apart and builds it again. The copy functions are texel source written by the checker per type (`send__<type>`), parsed and checked
    like user code, so all three backends run the same code.
  - **Class copies keep the graph's shape:** a type that reaches a class gets a `memo` (object address to its copy). The copy of a
    class allocates the new object first (`zeroed(K)`), records it, then fills the fields; an object reached twice is copied once and a
    cycle finds its own copy. A class may define `fn thread_copy(self): K` to take over (used by `Mailbox` to give out another handle on
    the same queue). Not copied yet: classes with subclasses or interfaces (the extra fields of the subclass would be lost), and
    `weak` fields, so a tree with weak parent links cannot be sent.
  - **Mailboxes (`Mailbox[T]`, built):** a queue in the runtime (`tx_mbox_*` in `rt.h`, a mutex and condition variable, the queue
    counted with an atomic) that any thread holding a handle can send to and receive from. A message is a copy made by the sender,
    wrapped in an object that a raw pointer owns while it is queued, and taken by the receiver under the lock; so no object is used
    by two threads at once. `send` never waits (unbounded), `recv` waits, `try_recv` does not, `close` wakes the waiting receivers.
    Handles go to threads through `thread_copy`. The runtime is reached from std through two generic builtins, `rt_call(T, "name",
    args)` and `rt_ptr("name", args)`, which call a function of `rt.h`.
  - **`await box.recv_async()` (built):** a task waits for a message while the scheduler of its thread runs the others. It looks again
    every 2 ms (a timer of the scheduler) instead of being woken by the sender, because the scheduler of one thread has no way to be
    woken from another yet; a message can wait up to 2 ms. A waiting scheduler already spins on the clock (`sleep_ms`), so this adds
    little. A real wake-up needs a runtime wait with a timeout (a condition variable shared by the mailboxes and the timers): later.
  - **Top-level `var`s are per thread (built):** the C backend declares them `TX_TLS`, and a new thread begins with `thread_enter()`
    (it runs `__init_globals`: every thread builds its own copy from the initial values) and ends with `thread_leave()` (releases
    them). So every thread has its own `SCHED` and can run its own scheduler. Where there are no threads (interpreter, JIT) the eager
    worker runs in the starter's thread and **shares its globals**: a worker that changes a global is seen there, unlike in the compiled
    program. Fixing that needs a save and restore of the globals around the eager call: not built.
  - **Not built for mailboxes:** `select` over several mailboxes, timeouts, a bounded queue, one handle that is only a sender or
    only a receiver, a wake-up from another thread.
  - **Compiler pieces:** `raw_thread_start` / `raw_thread_join` (builtins; the C backend then defines `TX_THREADS` and the driver adds
    `-pthread`), `sendable_copy(x)`, `obj as c.void*` and `p as Class` in `unsafe` (the pointer owns one reference, as Rust's
    `Box::into_raw` and `from_raw`), `f[A, B]` as a function-pointer value, and generic inference through `fnptr` parameters.
  - **Where there are no threads** (interpreter, TinyCC JIT: the tag `threads` is false) `spawn_thread` runs the worker at once; same
    result, no parallelism (D3). `rt.h` has `tx_thread_start`/`tx_thread_join` over pthreads and Win32 threads.
  - **Checked by:** `tests/texelc/thread_basic.texel` (50 workers, strings, arrays, a struct, an unjoined thread) and `thread_types.texel`
    (every sendable kind, nested, original unchanged) on all backends with the leak check, four error tests, and ThreadSanitizer
    (clang, 30 runs, no report). ThreadSanitizer found a real race while this was written: the starter released its own temporary
    references to the pack after the worker had started. The fix is a rule: everything the starter does to counts the worker will touch
    happens inside `pack_raw`, whose temporaries die when it returns, before the start (the compiler holds a statement's temporaries until
    the end of the enclosing block).
  - **Not built:** `run_blocking`, a worker pool, a `threads` answer for wasm (the tag is true on wasm only when built with isolation:
    not decided), the eager workers' own globals (above).
  - **Found on the way (fixed in both compilers):** a call through a function pointer never released a counted temporary argument and
    never marked a counted result as owned (a leak).

Multi-clause block macros: Nim's parser hard-codes six continuation keywords (`do`, `of`,
`elif`, `except`, `finally`, `else`) that attach to a preceding block call. We need a
rule for user-defined continuations (`catch`, ...); open.

## Lessons we measured (so we don't re-learn them)

- wax and Haxe: "common subset of targets" still diverges on integer overflow,
  `%`, string length, map order. Define semantics in the language; compare backends.
- py2many/depyler: translating high-level code to Rust failed on overflow,
  aliasing and ordering (silent wrong answers); c2rust only works by emitting `unsafe`.
- Sanitizers catch bugs only on executed paths: a program with two memory bugs ran clean.
- Nim: backends (VM + C) are about a fifth of its compiler; ARC/ORC runtime is
  ~1,200 lines; VM FFI is ~200 lines of libffi because values use C layout.
- Crystal's interpreter was announced experimental in 2021 and lacked closures
  and exceptions: a second implementation is expensive; test it against the first.
- Rust as a target: stable ABI missing, shared mutable objects need `Rc<RefCell>`,
  binaries ~30x larger for hello world (351 KB vs 11 KB).

## Milestone 1 notes (what building the C backend settled)

- **Core/backend split** is enforced: see docs/ARCHITECTURE.md. The IR's semantics live in
  `selfhost/ir.texel`; `tests/programs/` is the cross-backend comparison.
- **Aborts:** `texel: <what> at <file>:<line>` on stderr, exit status 101, stdout kept.
  Checked: signed `+ - *`, `/` and `%` (also by zero, and `MIN / -1`), negation of the minimum,
  shift counts, negative or overflowing left shifts, float-to-integer casts.
- **Number literals take their type from context** (`let x: u8 = 255`, `x + 1`), default `int`
  (`ptrdiff_t`); one that does not fit is an error. Suffixes `u`, `ll`, `ull`, `f` as in C.
- **Strings so far:** `str` is a pointer and byte length; literals only. A string with `#{}`
  works only as the argument of `print` (it writes the pieces, no allocation). Floats print with
  `%g`, or fixed with `#{x:.N}`. This is provisional until heap strings exist.
- **Reserved names:** `tx_` and `__` prefixes belong to the compiler and runtime; user functions
  are `u_<name>` in the generated C.
- **Verified by tests:** 28 programs run on gcc (UBSan + ASan, no recovery), gcc `-O2` with the
  portable runtime path, and clang; 18 more must be rejected with the right message. No sanitizer
  report on any of them.
- **Structs and pointers (Milestone 2):**
  - `struct` is a value type: copied on assignment, argument and return. Methods are `fn` inside
    the struct; the first parameter is `self` (by value, read-only) or `var self` (the callee may
    change the caller's struct; the call site needs a variable or field, and it is passed by
    pointer). No other parameter may be `var`. No static functions on types yet.
  - Construction is `Point(x: 1.0, y: 2.0)`, fields by name in any order, defaults from the
    declaration, a missing field without default is an error.
  - `T*`, `&x`, `*p`, `p->x`, `p[i]`, `alloc(T, n)`, `free(p)` and a pointer cast need `unsafe`;
    `sizeof(T)` and `NULL` do not. `alloc` zeroes the memory. `.` on a pointer is an error, so is
    `->` on a value. Pointers are conditions (NULL is false) and compare with `==`/`!=` only.
  - **Evaluation order is left to right**, because C leaves it unspecified and gcc and clang
    differ. The front end hoists operands into temporaries when two of them contain calls.
  - `let` structs are immutable all the way down (`p.x = 1` is an error); `var self` methods
    cannot be called on them.
  - Generated C is now compiled with `-Werror` in every test configuration; unused-variable
    warnings are switched off for generated code (a texel-level warning can come later).
- **Calling C (Milestone 3):** `import c "stdlib.h" as libc` reads the header with **libclang**
  (loaded only when a C header is imported; `clang-libs`/`libclang1` needed at development time),
  in the same `-std=c11` mode and with the same `-D`/`-I` as the final compile. Measured: 0.08 s
  for stdlib.h, 0.33 s for SDL.h (a JSON AST dump of SDL.h took 3.9 s and 217 MB).
  - Declarations are indexed by name and converted only when used, so a header may contain
    things texel cannot express. Functions, variables, typedefs, struct/union/enum tags, enum
    constants and object-like macros that are integer or float constants are supported.
  - C's own types are the `c.*` namespace (`c.long`, `c.ulong`, `c.longlong`, `c.ulonglong`, `c.char`, `c.schar`, `c.uchar`, `c.wchar_t`,
    `c.void`, ...). Those that differ between targets are never equal to `int32_t` and friends. `c.int`, `c.uint`, `c.short` and
    `c.ushort` are the same types as `int32_t`, `uint32_t`, `int16_t` and `uint16_t` (every target we build for; `rt.h` has a
    `_Static_assert`). stdint names and `size_t` map to texel's types; other
    typedefs are looked through; `const` is dropped (the generated call casts back to C's exact
    spelling where C needs it: `const char **`, callbacks taking `const void *`); enums are their
    integer type.
  - Calling a C function needs `unsafe`. Integer and float constants (`libc.EXIT_FAILURE`) behave
    like literals: they take the type the context wants, and must fit it.
  - C structs: complete plain structs expose their fields and can be built with
    `libc.div_t(quot: 1, rem: 2)` (fields left out are zero). A `union` exposes its members too: they share the same bytes, so one value is
    built from one member (`Num(i: 5)`; naming two is an error) and read through any. Unions go by value and inside structs, compiled and
    interpreted (the interpreter describes one to libffi by the x86-64 System V rule: each 8 bytes is an integer or a float chunk).
    A nameless struct or union member (`struct { int kind; union { int i; float f; }; }`) is reached as if its members belonged to the outer
    struct (`s.i`); a literal cannot set them (build it, then assign). A bit-field reads and writes like any member and wraps to its width as in
    C; its address cannot be taken. The sizes, alignments and offsets of imported structs are the C compiler's own (libclang), so `#pragma pack`,
    bit-fields and nameless members need no rules of texel's own; `texelc layout-check` has the C compiler verify them. The interpreter does the
    shifting and masking for a bit-field itself (little-endian machines only). What stays opaque (pointers to it still work) is a struct with a
    member whose type has no name (`struct { int x; } inner;`), a bit-field that spans more than 8 bytes, or a type that is not defined in the
    header; the error for building or reading one says which. `const struct T *` is a pointer to `T`.
  - Variadic functions (`printf`) work; extra arguments must be pointers, `double`, or integers of
    at least 32 bits, so no C default promotion is ever silent.
  - Function pointers: `fn(c.int, c.int): c.int` is a type; a texel function can be passed where C
    wants a callback, and called through a pointer variable.
  - `c"text"` is a C string literal (`c.char*`). `str` to C string is not done yet.
  - Linking is by the driver for now: `-l sqlite3`, `-I dir`, `-D NAME`.
  - Tests: libc (qsort callback, printf, strlen), a real library (sqlite3), libm, C structs.
- **Not done yet:** classes (reference counting), arrays, `Result`, `str` building, `T?`, macros,
  `import`, `@nogc`, `Arena`. The compiler rejects each with "is not supported by the compiler yet".

- **Reference-counted classes (Milestone 4a):** `class` is a counted reference type;
  `Name.new(field: value, ...)` builds one (every field needs a value or a default, `Name(...)`
  is an error). `Name?` is the nullable form: `NULL` converts only to it, a plain `Name` converts
  to `Name?` but not back, fields and methods reached through a `Name?` abort with
  "null reference", and `if p` / `p == NULL` test it. Class methods take `self` (no `var self`:
  the object is already shared and mutable). The front end owns the retain/release placement
  (see the IR header); the runtime is about 70 lines in `rt.h` (`tx_obj` header with count and
  destructor, a pending queue so freeing a long chain does not recurse, `-D TX_LEAKCHECK` makes
  the program fail with status 102 if objects remain at exit). Tests run with the leak check on.
  **Not done yet:** weak references (cycles leak, and the leak check reports them), `own T`,
  `unmanaged`/`managed`, classes holding `str`/`array`, inheritance, class-typed globals.
- **Later: swappable memory profiles.** Retain/release/alloc stay explicit IR instructions
  behind `rt.h`, so a profile (plain counting, counting plus a cycle collector, arena-only,
  no-heap for `@nogc` firmware) can be chosen per build, as Nim offers several collectors.
  Ideas to borrow when we get there: allocators as values (Zig, Odin), `defer`/`errdefer`, a
  leak-reporting test allocator, arenas, Pony-style reference capabilities for isolated workers.

- **Strings, arrays (Milestone 4b).** `str` is `{pointer, length, owner}`: a literal has no owner,
  a built string owns a counted, NUL-terminated buffer (`needsRc(str)`, so every ownership rule
  above applies unchanged). `"a#{x}b"` anywhere builds one (printing uses the same writers, aimed
  at stdout or at the innermost string being built); `+` joins, `==`/`!=` compare bytes, `.len`
  is `size_t`, `s[i]` is a checked `uint8_t`. `array[T]` is a counted growable **reference** type
  (like a class: `let b = a` shares it, a callee's `push` is visible to the caller), with literals
  `[1, 2]`, `[]` (needs an expected type), checked indexing and assignment, `.len`, `push`, `pop`
  and `for x in a` / `for i, x in a` (the position is `size_t`). The C backend generates one
  struct and a few `static inline` functions per element type.
- **Enums, match, generics, Result (Milestones 5-6), syntax PROVISIONAL.**
  `enum Color` with plain variants is an `int32_t` in C (`Color.Red`); variants with payloads
  (`Circle(r: double)`) are a C tagged union: `{ int32_t tag; union { struct {...} v_Circle; ... } u; }`,
  a value type that retains/releases its counted fields. `match x` with `| Variant(a, b) => ...`
  arms is exhaustive (the error lists the missing variants), is an expression, and also works on
  integers, bool and `str` (those need `| _ =>`). Type parameters are written `struct Pair[A, B]`,
  `class Box[T]`, `enum Opt[T]`, `fn first[T](a: array[T]): T` and are monomorphised: one C type or
  function per distinct argument list, named `Pair__int32_t__str`. Inference uses the arguments and
  the expected type, and says what to annotate when it cannot. `Result[T, E]` (`ok`/`err`) and
  `Option[T]` (`some`/`none`) are ordinary generic enums from a small prelude; `r?` returns the
  err from the enclosing function (whose own Result must have the same E), `a ?? b` falls back for a
  NULL `T?`, an err or a none, and `a ?: b` falls back for a false/zero condition. A `void`
  payload takes no storage: `Result[void, str]`, `ok(void)` or `ok()`.
  Not yet: methods on enums, nested patterns, guards, `Option` through `?`, `?` on `T?`.

- **Exporting a library (Milestone 7).** `@export` on a function or class, then
  `texelc build --lib x.texel` writes `libx.so` (`.dylib`/`.dll` on macOS/Windows; only the Linux
  path is tested) and `x.h`. Everything not exported stays hidden (`-fvisibility=hidden`). A function
  is exported under its own name. A class becomes an opaque handle with `snake_name_new(fields
  without defaults)`, one `snake_name_<method>(self, ...)` per method (a method starting with `_`
  is private) and `snake_name_release(self)`, which drops the caller's reference. Only C-shaped types
  cross: integers, floats, bool, pointers, plain enums and classes; `str`, arrays, enums with values
  and structs by value are rejected with the reason (they need a C-visible layout first). A runtime
  abort (overflow, bad index) still ends the host process with status 101. Tested from Python
  (`ctypes`) and from a plain C program using the generated header: `tests/export.sh`.

## Memory model: what Lua's collector taught us (2026-12-20)

Read from the Lua 5.5.1 sources: `lgc.c`, `lgc.h`, `lmem.c`, `lstate.h`, `lobject.h`.

- **Lua:** precise tri-colour mark and sweep, incremental by default (`GCpause` 250%, `GCmul` 200%,
  paced by allocation debt), optional generational mode (ages new/survival/old/touched), write
  barriers on stores into black objects, roots = thread stacks + registry + global metatables,
  `__gc` finalizers with resurrection, weak tables and ephemerons resolved in the atomic phase,
  an emergency full collection when `malloc` fails. Header 16 bytes per object, `TValue` 16 bytes.
- **Measured here (one run each):** binary-trees depth 16: Lua incremental 1.98 s / 65 MB,
  generational 2.00 s / 64 MB, collector stopped 2.01 s / 662 MB. The same workload in C:
  hand-managed 0.39 s, reference counting with moves 0.39 s, naive retain/release 0.40 s (0.46 /
  0.51 / 0.54 s at -O0, so it was not optimised away). Pointer chasing over a 1000-node list:
  borrowed pointers 0.27 s, naive retain+release on every step 0.41 s (+52%), Lua 7.65 s.
  So reference counting costs little when allocation dominates and noticeably when traversing;
  neither comes near the cost of interpretation itself.
- **Decision: one memory model for every backend, and it is reference counting.** A tracing
  collector in the interpreter next to counting in compiled C would make programs observably
  different (when destructors run, whether cycles are freed), which breaks the rule that every
  test runs on every backend. Tracing also needs the roots: compiled C has no stack maps (it
  would need a shadow stack or a conservative scan), and a C caller holding a texel object would
  be invisible to it (Lua solves that with its stack-based API and `luaL_ref`). With counting,
  a C caller just holds a counted reference.
- **Retain and release are explicit IR instructions** inserted by lowering, never a backend's own
  business. The interpreter executes the same instructions, so destruction order is identical by
  construction, and its cost hides behind instruction dispatch.
- **To borrow from Lua:** intern short strings (Lua: up to 40 bytes) for cheap equality and map
  keys; pace nothing (counting has no pacing) but free large graphs iteratively, not recursively,
  to avoid deep recursion and long pauses; no resurrection (retaining an object while its
  destructor runs is an error); abort with "out of memory" instead of an emergency collection.
- **Not borrowed:** `TValue` tags. texel is statically typed, so interpreter slots can be raw
  8-byte values; that is only workable because counting needs no per-slot type map.
- **Cycles (built 2026-12-23):** weak references, and a trial-deletion cycle collector over candidate roots (Bacon and Rajan, as in Nim's ORC) in the shared
  runtime, so every backend behaves alike; see `CYCLES.md`. Heavily cyclic structures (scene graphs, DOMs) are where a tracing collector would still win.

## Reference counting next to manual memory: the boundary rules (2026-12-20)

Counting is the collector that coexists best with manual memory (Swift, Nim ARC, Objective-C ARC,
Rust `Rc`): it never scans memory, so raw memory needs no registration with it. A tracing
collector would have to scan raw memory or forbid references in it. The cost is four explicit
rules at the border, all checked by the compiler:

1. **A class reference becomes a raw pointer only by `unmanaged(x)`**, which transfers one count to
   the raw side; `managed(p)` adopts it back. Nothing converts implicitly in either direction.
   This is also how a class instance goes through C's `void *userdata`.
2. **`alloc(T, n)` and `Arena` take only plain types**: no class, `str` or `array` inside (a
   "trivial" type). `free` could not run the destructors, and a count stored in raw memory is
   never released. Rejected with a message that names the offending field.
3. **`free` accepts only pointers from `alloc`**, never a class instance. There is no way to
   destroy a counted object early; a variable gives its count up by going out of scope or by
   `drop x`.
4. **Raw pointers into counted objects** (`&obj.field`) are legal in `unsafe` and may dangle.
   The sanitizers are what catch it; the compiler does not.

**When the caller holds an argument (decided 2026-12-22, after two use-after-free holes were found).** A counted argument is passed
borrowed: no count changes on the call. That is only safe while nothing the callee runs can free what it lends. So the caller takes a
reference of its own for the call unless the argument is a plain *local* variable, which only the current function can assign. It
holds: a field or element (`f(x.items)`, `f(xs[0])`), a **global** (any function can assign it), and a local that is also passed to the
same call as a `var` argument or as the receiver of a method that changes it (`f(xs, xs)`, `p.merge(p)`). The same rule makes `match`
look at a global through a copy. Cost: one retain/release pair per held argument; `--opt` removes the pairs it can prove are not needed
(`ARCHITECTURE.md`). Tests: `global_borrow`, `var_arg_alias`, `opt_alias`.

`@nogc` stays a plain check on the IR: since retain and release are explicit instructions, a
function containing none (and calling only such functions) passes. Borrowed parameters mean a
`@nogc` function may still receive class references and read through them; copying one out
(`let n = obj.next`) is a retain and is rejected.

Deterministic destruction is what makes the manual tier pleasant rather than hazardous: files,
locks and C handles wrapped in a struct with a destructor are released exactly when they go out of
scope, in both backends.

Open: a **unique owner** type (`own T`: one owner, moves, freed at scope end, no count at all) as
a safe middle between counted and raw. Move checking is far simpler than borrow checking; it would
be the answer for hot paths that today need raw pointers. Not started.

## Lessons from Revo (read from its repo, December 2026)

- Bodies are single expressions; `do ... end` only groups several. Indentation is
  cosmetic there. We use indentation instead, but keep one-line bodies.
- It removed its own macros (`macro` keyword, quasiquote, proc macros) in the
  unreleased version, after a long rewrite; the website still describes them.
  Macros are the first thing to break the type checker and LSP: design for that.
- Fast-ish interpreter design: register bytecode, NaN-boxed values, mark-sweep GC,
  cooperative fibers on a run queue with a global lock. On `fib(32)` it ran slower
  than CPython 3.14 and Lua 5.4 (prebuilt binary, one test): compile to C for speed.
- Its FFI is libffi, declared by hand at runtime, POSIX only; strings are copied.
  Values are handles (ids), not pointers, so C cannot see them: opposite of our C layout.
- Fibers are easy when frames live on the heap; in compiled C they need stack
  switching, which wasm lacks. Open question 4 stays open.

## First steps

1. Write ~8 example programs in the syntax we wish to have (hello, fib, a class
   with mutable state, a pipe, a macro DSL, a C call with a callback, a build
   script, a function exported to Python). They become the test corpus.
2. Specify the AST: node kinds, quote/unquote rules, from those examples.
3. Tracer bullet: parser -> AST -> printer round trip -> typed IR -> C for
   ints, functions, `if`/`while`, `print`; run through `cc`.
4. Three one-day spikes on the riskiest assumptions: compile-and-run macros
   (latency, same-file use); libclang import of one real header; reference-count
   codegen for one class.
5. Interpreter once the IR is stable.

- **Modules (PROVISIONAL, implemented in `selfhost/modules.texel`):** `import a/b` reads `a/b.texel`
  relative to the importing file; `import std/x` reads texel's own library from `std/`, which is
  embedded in the compiler (add a file to `std/` and to the table in `modules.texel`). Each module is
  parsed once, imports first, and the declarations are merged for the checker (since modules v2/v3 each module keeps its own names:
  `import x as y`, `y.name`, `_private`, and a clash is renamed `module__name`; see "Modules, v2" below and `FEATURES.md`). Your own declaration silently replaces one from `std/prelude`, which every
  program imports implicitly (Result, Option, map, filter, fold, sum, take...). Import cycles are
  an error. All positions are global offsets in one `SourceMap` (`diag.texel`), so errors, `#line`
  directives and abort messages name the right file. `@export` works in any module, so a library
  can span files. `std/math` wraps libm through a C import, so it needs libclang at build time.
  Open: qualified access and privacy (a leading `_`?), top-level `const`, `link "lib"` so a module
  can say what it must be linked with, a package manager and lockfile.

- **Evaluation order (fixed):** operands and arguments run left to right even when a later one
  needs statements of its own (ternary, interpolation). Each lowered operand records where its
  statements ended (`IExpr.at`), and `sequenced` puts earlier operands' temporaries there.
  Still not covered: a plain local read followed by a block expression that assigns it.

- **Weak references (implemented, PROVISIONAL syntax):** `weak[T]` for a class `T`. `weak(x)` makes one
  from `T` or `T?`; `w.get()` gives a `T?` that is a new strong reference, or NULL once the object is
  destroyed; `NULL` is a valid weak value (the usual default). A weak reference has no fields of its
  own: you must `get()` first. This breaks cycles (`parent: weak[Node]`) without a cycle collector.
  Runtime: each object has a strong and a weak count; at strong 0 its drop releases what it holds,
  and the memory goes when the weak count is 0 too (as Rust's `Rc`/`Weak`). A drop holds one weak
  count while it runs, so an object may weakly reference itself. Strong-strong cycles are freed by the cycle collector
  (`collect_cycles()` runs it now; `CYCLES.md`); `weak[T]` still frees sooner and says what you mean.

- **Top-level `const` (implemented):** `const NAME: T = value` or `const NAME = value`. The value must
  be a number, bool or string literal expression (it may use other constants); it is written out at
  every use, so a constant has no storage, no address and no initialization order. Without a type it
  takes the one its use needs (`let b: u8 = N`). Top-level `var` (global mutable state) exists
  (`var x: T = value`, set by `__init_globals` before `main`); once threads exist each thread gets its own copy.

- **Maps (implemented, PROVISIONAL):** `Map[K, V]` is an ordinary generic class in `std/prelude.texel`
  (open addressing, written in texel): iteration is **insertion order, defined, on every target**. Keys
  are integers, bool or str (what the `hash` builtin accepts: splitmix64 / FNV-1a). Methods: `set`,
  `at` (aborts if missing), `get` (an `Option`), `has`, `remove`, field `count`. Sugar, all rewritten
  to those methods by the checker: `{k: v}` (types from the context or the first pair; `{}` needs a
  type), `m[k]`, `m[k] = v`, `m[k] += v`, `for k, v in m` / `for k in m`. Do not add keys to a map
  while looping over it (growth replaces its arrays; entries could be skipped or repeated). Removed
  entries leave a hole until the next growth. New builtins: `hash(x)` and `panic("literal")`.
- **Parser fix:** an `if` on the line after `else` is a nested statement, not `else if`.

- **Macros (SPIKE, `selfhost/macros.texel`, `std/ast.texel`):** a macro is ordinary texel code over an
  `Ast` class (kind, text, kids, source span). Each expansion round the compiler writes a small
  texel program (the macros as functions, plus a `main` that builds every invocation's arguments
  as `Ast` values, calls the macro and prints the result), compiles it with the normal pipeline,
  runs it, reads the printed trees back and splices them in. Measured here: a no-macro program
  builds and runs in 0.10 s, one round of macros adds about 0.2 s, and example 05 (comp, three
  macros, nested `assert_eq` inside `test`, so several rounds) takes 0.68 s, all with gcc `-O0`.
  - `quote ... ` builds `Ast`; `$x` is `lift(x)`: an `Ast` stays, `str`/`bool`/numbers become
    literals. `$x` alone as a statement splices x's statements into the quoted block.
  - `source(a)` is the text the programmer wrote; `ast_dump(a)` prints `Binary(+, Int(1), ...)`.
  - `comp expr` runs the same way and is replaced by its value (a literal).
  - Expansion is outermost first, and results are scanned again, so macros may expand to macros.
    A macro's output spans point at the invocation, spliced arguments keep their own spans, so
    type errors land on the right line. Output a macro prints goes to stderr.
  - Macro results that are blocks keep a scope of their own; the printer writes such a nested
    scope as `do` plus an indented block (new statement), so `texelc expand FILE` prints valid
    source after expansion.
  - Because macros work on trees, `twice(1 + 2) * 2` is right: there is no textual precedence trap.
  - **Hygiene (done):** a local the quoted code introduces itself (`let`, `var`, `for`/lambda variable, `match` arm
    binding, parameter) is renamed per expansion (`tmp` -> `tmp__h0_3`) everywhere the quote uses it, and
    code passed in with `$x` is never renamed, so `swap(tmp, other)` works. To introduce a name on purpose:
    `let it = ident("it")` in the macro, then `let $it = $value` in the quote. Names the quote only uses
    (functions, the caller's variables) are resolved where the expansion lands, so a quote cannot
    refer to a function the caller has shadowed. Limits: a quote like `let x = x + 1` (shadowing the caller's
    `x` from inside the quote) renames both; `texelc expand` shows the renamed names.
  - **Not done:** macros calling
    functions of the program being compiled, a macro defined in an imported module, type-aware
    macros (they see syntax only), user-defined clauses like `try ... catch`, caching driver
    builds, and mapping errors inside a macro body back to the macro's source (they show the
    generated driver file).

- **See also:** `docs/FEATURES.md` lists everything that is not plain C and what it stands for;
  `docs/CYCLES.md` compares how other languages handle reference cycles and why `weak[T]` looks the way it does.
- **C callbacks:** a lambda that captures nothing is accepted where a `fnptr(...)` is expected (it becomes a
  plain C function); one that captures is an error pointing at the captured name.
- **Windows (early check, `tests/programs.nim`):** programs are also cross-compiled with
  `x86_64-w64-mingw32-gcc` and run under `wine` (`--runner wine`) when `TEXEL_WINDOWS=1 tests/run.sh` (about
  5 minutes; off by default). All pass, except that programs which
  `import c` are skipped there: the header is parsed with the host's libclang, so cross-building them
  needs a `--target`. macOS, BSD and Android need real VMs and are deferred.

## Inheritance (implemented)

- `class Circle < Shape`: single inheritance, classes only. Inherited fields come first in `Circle.new(...)`;
  redeclaring one is an error. A `Circle` can be used wherever a `Shape` is expected (arrays, parameters, `?:`
  branches, returns); the other direction needs a checked downcast, which does not exist yet.
- **Overriding needs no keyword.** An override must have the same parameter types and result as the method it
  replaces, otherwise it is an error (so a typo in a signature is never a silent new method). Whether to
  require an `override` keyword anyway is still open: it would also catch a misspelled name.
- `super.method(args)` calls the base version without dynamic dispatch.
- **C layout:** the derived struct embeds the base as its first member (`s_Shape tx_base;`), so a `Circle *` is
  validly a `Shape *`. Everything lives in the root class's `tx_obj` header; no vtable.
- **Dispatch (closed world):** a call `s.area()` is compiled to a direct call unless some class derived from
  `s`'s static class defines its own `area`. Then it goes through `tx_vc_Shape__area`, an `if` chain comparing
  the object's drop function (unique per class) and calling the right version. Cost: a compare per overriding class;
  fine for small hierarchies, wrong for large ones. A class-id switch or a vtable pointer is the upgrade;
  it needs one more header word, which is the reason it is not there yet. Separately compiled libraries that
  add subclasses are impossible with this scheme, which is acceptable while the whole program is one unit.
- Not done: abstract methods/classes, interfaces/traits, downcasts (`x as Circle?`), `is` tests, generic classes
  that inherit or are inherited from, inheritance across `@export` (exported classes are opaque handles).

## @nogc, class `drop`, arenas, `x.f()` for any function (implemented)

- **`@nogc`** (on a top-level `fn`): a check over the typed IR (`selfhost/nogc.texel`). The function must not copy
  (retain), create, drop or return a counted reference (class, str, array, closure, weak), build a string, grow an
  array, create a closure, or call a closure. It may read the objects it is given, use raw pointers, `alloc`/`free`,
  and call C. Whether a *callee* counts references is inferred (fixpoint over the call graph, virtual calls
  included), so helpers need no mark; the error names the callee and what it does. Per-file `@nogc`, `@nogc` on
  methods and on generic functions: not done.
- **`fn drop(self)` in a class** runs when the last reference goes, before the fields are released; a base
  class's `drop` runs after the derived one. The object counts as alive (rc 1) while it runs; if the hook leaves
  a reference behind the program aborts ("kept alive by its drop method"). Structs cannot have one (copies).
  This is what makes RAII wrappers around C handles possible.
- **`Arena`** (`import std/arena`, written in texel): a fixed-capacity bump allocator. `arena.alloc(T, n)` gives
  a `T*` (16-byte aligned, not zeroed; `unsafe` only); `reset()` reuses the space; the block is freed by `drop`.
  Running out aborts rather than growing, because growing would move memory that pointers already point into.
  `Arena.alloc` is the one method the compiler special-cases (a type as its first argument).
- **Uniform call syntax:** when `x` has no method `f`, `x.f(args)` means `f(x, args)` if a function `f` exists
  (`parts.join(", ")`). Methods always win. This is the same idea as Nim's; say if you would rather not have it.

## `own[T]`: a unique owner (implemented, first version)

- **What:** `own[T]` is a pointer to one heap block holding a `T` (a struct or enum), with exactly one owner, no
  count and no cycles possible. `box(value)` makes one. It is freed when its owner goes out of scope, runs the
  value's own cleanup first (so a struct with `str` or `array` fields is fine). Spelled like `weak[T]` and
  `array[T]`, not `own T`; easy to change.
- **Moves:** using an `own` variable as a value moves it: `let q = p`, `f(p)` where `f` takes `own[T]`,
  `return p`, `arr.push(p)`, `Holder.new(p: p)`. The variable holds NULL afterwards, so freeing at scope end is
  correct even when the move happened in only one branch. The checker also rejects reading a moved variable
  (`was moved earlier`), a move inside a loop of a variable declared outside it, and moving out of a field or
  element (an owner has to stay where it is). Assigning a new value makes the variable usable again.
- **Using one in place:** `p.field`, `p.method()` and `*p` (a copy of the struct) work without moving and need no
  `unsafe`; mutation needs `var`. `own[T]` parameters are *owned* by the callee (it frees them), unlike every other
  parameter, which is borrowed.
- **Branches:** the two arms of `if`/`?:`/`match` each start from the same moved-state and the result is the union,
  so `if c: consume(p) else: other(p)` is fine.
- **Not allowed (yet):** `own[T]` inside a struct or enum (those are copied), captured by a closure, as a generic
  argument (`Option[own[T]]`), and no way to hand a *borrowed* `own` to a function: a function that only reads a
  value takes the struct (a copy) or a raw pointer in `unsafe`. A `ref`/`borrow` parameter mode is the natural
  next step and is the main gap.
- **Cost:** one `malloc`/`free` per box, nothing else; `box`, move and free are inlined helpers
  (`tx_box_*`, `tx_take_*`, `tx_own_free_*`). A `@nogc` function may use `own[T]` freely.

## `var` parameters, and lending an `own` value (implemented)

- `fn bump(var n: int)` takes the caller's variable itself (C: `int *n`, with the `&` and `*` written for you).
  Assignments to it change the caller's variable. The argument must be a place that may change (`var`
  variable, field, element); anything else is an error. Works for numbers, structs, enums, arrays, classes.
  Not for `own[T]` itself or in generic functions (yet).
- An `own[T]` can be passed where a `var T` is wanted (the block is changed in place, the owner keeps it) and where
  a plain `T` is wanted (the callee gets a copy of the value). So a function that only reads takes the struct;
  one that changes it takes `var`.
- **`ref p: T` (implemented):** a read-only borrow with no copy. The caller passes any value of type `T` (a place is lent
  as it is, a temporary is held until the end of the scope, an `own[T]` is lent without being given away); the
  callee gets its address (C: `const T *p`, `&` and `*` written for you). Inside, `p` and its fields cannot be
  assigned, a `var` method cannot be called on it and it cannot be passed on as `var`; passing it to another `ref`
  parameter is fine, reading it as a value (`let q = p`) copies. It protects the *variable and the struct fields*, not
  what a class reference or an array points to (those are shared, as with `let`). A `ref` cannot be returned, stored or
  captured by a closure, so it cannot outlive the call: no lifetimes needed. `ref` is a word only in parameter
  position. Not in generic functions or closures (like `var`). The caller must not change the lent value through
  another route during the call (C has the same rule for `const T *`; not checked).

## Interface inheritance (implemented)

- `interface Shape < Named, Greeter` extends interfaces (only interfaces). A class implementing `Shape` must provide
  every method of `Shape`, `Named` and `Greeter`; a `Shape` value has all of their methods and converts to `Named`
  or `Greeter` where one is wanted. `is`/`as` work across them. A method name may come from only one place: repeating
  a parent's method, or taking the same name from two parents, is an error (no diamond rules to learn).
- Dispatch is the same `if` chain over classes as before; through `Shape`, a parent's method uses the parent's dispatcher.
- Not done: default method bodies, generic interfaces, `weak[Interface]`.

## Build scripts (implemented, first version)

- `texelc build` (no file) runs `build.texel` in the current directory; `texelc build STEP` runs one step. A bare
  word that is not an existing file is a step name; `texelc build FILE.texel` still compiles a file.
- `std/build`: `builder()`, `b.exe(name, src)`, `b.shared_lib(...)`, `b.system_lib("sqlite3")` (checked with
  `pkg-config --exists`, a clear error naming the dnf/apt package otherwise), `target.link(lib)`, `target.flag(f)`,
  `target.build()`, `.run()`, `.check()` (sanitizers), `b.step(name, fn() ...)`, `b.go()`. Everything shells out to the
  same `texel` binary (the script receives its path as argument 1), so there is no second build language.
- New builtins `arg_count()` and `arg(i)` for the command line; the driver also accepts pkg-config's joined `-lfoo -I/x -L/y -DX`.
- Not done: `b.install`, dependency graph / incremental builds (every build recompiles), caching, Windows (the
  pkg-config substitution is POSIX shell), named arguments like `test_all(sanitize: true)`.
- Found on the way: a lambda whose body was a call returning nothing (`fn() app.run()`) silently did nothing.

## Modules, v2 and `@nogc` everywhere (implemented)

- `import std/math as m` / `import lib/shapes as s` and `m.sqrt(x)`, `s.Vec2(...)`, `m.Color.Red`: the compiler rewrites
  `alias.name` to `name` and reports `module X has no name`. Without `as` the alias is the last path segment
  (`math.sqrt`). **Superseded by v3** (tested 2026-12-22): two modules may define the same name, even a `_private` one; the clashing
  definitions are renamed `module__name` underneath, the plain name works when only one imported module has it, and is an error saying how to
  qualify it when several do. A variable with the same name as an alias wins (the alias is then not rewritten in that file); use `as`.
- **Privacy:** a top-level name starting with `_` is private to its file; mentioning it in another module is an error.
  (Private names used to be unique program-wide; with v3 two modules can both have a `_helper`.)
- `@nogc` now works on methods (`@nogc` on the line before the `fn` inside a class or struct) and on generic
  functions (it applies to every copy made for a type). A lambda that copies a counted reference or builds a closure
  is rejected inside a `@nogc` function like any other code. Per-file and per-class `@nogc` are not planned: write it on
  the functions that need it.

## `own[T]` inside enums, `Result` and `Option` (implemented)

- An enum may now hold an `own[T]` (so `Result[own[Config], str]`, `Option[own[T]]`). Such an enum is *move-only*, like
  `own[T]` itself: `let b = a` moves it, a function parameter of that type is owned by the callee, assigning a new
  value makes a moved variable usable again, and a closure cannot capture it.
- Taking the payload out is a move out of the enum: a `match` arm that binds an `own` payload, `r?` and `a ?? b`
  consume the enum variable (reading it again is `was moved earlier`). Matching an enum held in a field or
  element is rejected (`cannot move an own value out of this place`), because that would leave the field broken.
  Arms that bind nothing, or bind only copyable payloads (`err(e)`), do not move anything.
- Still not allowed: a *struct* holding an `own` (structs are copied), and a `var` parameter of move-only type.
- Under the hood: enum values are moved with `memset`-to-zero in a `tx_move_*` helper, so the old variable holds
  variant 0 with NULL pointers and its scope-end release frees nothing. The copy helper that C needs to
  compile generated code aborts with "an own value was copied" if the checker ever let a copy through.

## Consolidation fixes (implemented)

- **Map changed during a `for` loop:** adding or removing a key while `for k, v in m` walks the map used to
  misbehave silently, because growth rebuilds the arrays the loop indexes. A version counter (`changes`) is now
  checked at the top of each iteration and aborts with "a map was changed ... collect the keys first". Changing
  a value (`m[k] = v + 1`) is fine, and so is removing a key and leaving the loop at once.
- **Evaluation order:** operands are evaluated left to right as before, and now an earlier operand that reads a
  field, element or pointee, or a variable passed to a `var` parameter, is snapshotted when a later operand
  contains a call that could change it. `c.n + c.bump()` and `pair(b, inc(b))` give the same answer on
  gcc, clang and every `-O` level (gcc used to give a different one). The check is conservative: a plain local
  variable that no later call can reach is not copied.
- **Windows (mingw + wine):** programs that `import c` now run there too. libclang is given
  `--target=x86_64-w64-mingw32` and mingw's own include directories, so the declarations match what is compiled
  (only the sqlite programs are skipped; there is no mingw sqlite). `_USE_MATH_DEFINES` is defined for `M_PI`.

## Interfaces, `is` and downcasts (implemented)

- **Interface:** `interface Shape` with method signatures (no bodies, no fields, no generics). A class lists
  interfaces after `<`, in any order with at most one base class: `class Circle < Base, Shape, Named`. Conformance is
  nominal and checked where the class is declared (`class C does not implement Shape.area`, with the signature to
  add); inherited methods count, and subclasses conform when their base does. Interfaces do not inherit
  from interfaces yet, and only classes can list them (a struct has no object header to dispatch on).
- **Values:** a `Shape` is a counted reference to some object, like a class reference (`Shape?` may be NULL, it can
  sit in arrays and fields, and it is retained and released as any class is). A call through it becomes
  `tx_vc_Shape__area(obj, ...)`, an `if` chain over the classes that conform, picked by the object's drop
  function, exactly the mechanism used for overridden methods. Cost: O(number of conforming classes) per call, no
  tables; closed world only, so a plugin loaded at run time could not add a class (this has to change if we
  ever load code dynamically).
- **`x is T`** (T a class or interface): false for NULL, otherwise whether the object's class is T, derived from
  T or conforms to T. It is an error when no class could ever be both (`A can never be a B`).
- **`x as T`:** a base class or interface is an upcast; `T?` to `T` is a null check; going down (base to derived,
  interface to class, class to interface it conforms through a subclass) is a checked downcast that aborts with
  "this object is not a T" (or "null reference"). `x as T?` yields NULL instead of aborting. The cast only
  looks at the object: it shares it, and a fresh owned value is kept in a temporary so it is released on both paths.
- **No flow typing:** `if x is Circle` does not make `x` a `Circle` inside the block; write
  `let c = x as Circle?` and test `c`, which is the usual C idiom.
- **Not done:** interface inheritance, default method bodies, `weak[Interface]`, exporting interface-typed
  functions with `@export`, abstract classes (an interface plus a base class covers it), and the `override` keyword.

## Interpreter and REPL (implemented)

See `docs/ARCHITECTURE.md` ("The interpreter, and keeping it the same as the C backend" and "The REPL") for what runs,
what does not (calling C beyond libm, reinterpreting memory, `fnptr` to C) and the four rules that keep it in step
with the C backend. Next for it: libffi for C calls, and a C-compatible memory layout so compiled and interpreted code
could share objects (also what mixed-mode debugging and live code replacement would need).

## Ideas from Rift (a small C-like language that transpiles to C; its sources were read, not run)

Worth taking, in this order:
- **Tags instead of `#ifdef`** (implemented, see FEATURES.md): `@linux` / `@windows` (and `!tag` for "not") in front of a declaration; only the matching
  one exists. This is the per-target selection we want for libraries (a package's supported targets could be derived
  from the tags it uses, as discussed earlier). Cheap: a filter on declarations before checking.
- **Flag enums:** `flagenum State` where members get bit values (`1 << n`, with `A | B` combinations) and checked
  `|`, `&`, `~`. Fits C interop, where flags are everywhere; our `enum` has no values yet.
- **Operator overloading** (implemented): operators are free functions `fn +(a: Vec2, b: Vec2): Vec2`, overloaded by operand types.
Not taking: function overloading (it clashes with C interop and inference; UFCS and defaults cover most of it), `native`
declarations (our header import is stronger), C++-style namespaces (modules with `as` already do the job).

## Function overloading: decided against, for now

Operators are overloaded by operand types because they must be (`Vec2 * double` and `double * Vec2` are different
things). Ordinary functions are not, for these costs and this gain:
- **Literals.** An integer literal takes its type from context (`f(1)`); with `f(int32_t)` and `f(int64_t)` both
  present the context is the thing being chosen, so every call with a literal needs a tie-breaking rule.
- **C interop.** C has no overloading; imported functions keep one name, and texel functions exported with `@export`
  must have a single C name anyway. Two rules (overloaded in texel, not in C) mean more to learn.
- **Messages.** "no function `f` takes (A, B)" with a list of candidates replaces the current one-line signature error.
- **What it buys.** Calling `show(x)` for several types. Generics (`fn show[T](x: T)`) and interfaces already do that,
  and pipes/UFCS make `x.show()` read well.
Revisit if real programs keep reaching for `print_int` / `print_float`-style names.


## Flag enums and interface defaults (implemented)

- `flags Perm` + one name per line: desugared before type checking into a struct with a `uint32_t bits`, the operators
  `| & ^ ~ ==` and the methods `has`, `any`, `is_empty`, `names`; `Perm.Read` is the value with bit 0 set (names take
  bits in order, at most 32). No backend work: it is texel source generated and parsed (idea from Rift). Not done:
  explicit values (`Read = 0x10`) for wrapping existing C flag constants, other widths, `match` on flags.
- An interface method with a body is a default: classes that list the interface (directly or through an extending
  interface) and have no method of that name, own or inherited, get a copy of it before type checking. A class with two
  defaults of one name from unrelated interfaces must choose (error otherwise). The body is only checked in the classes
  that receive it, so an unused default is not type-checked.

## Embedding the interpreter in a C program (plan)

Question: can texel be embedded the way Lua is (a C host loads scripts, registers C functions, calls script
functions), with decent speed? Yes, and static types plus C's memory layout make the wiring simpler than Lua's stack API.
Measured today (fib(30), one run, this machine): Lua 5.4 0.16 s, texel interpreter 2.2 s (a tree walker written in Nim),
texel compiled to C about 0.05 s of run time. So the current interpreter is about 14x slower than Lua on call-heavy code,
and it is a Nim program, not a C library.

What embedding needs, in order:
1. **C layout in the interpreter** (next step): values live in C memory with the compiled program's layout, so the host
   and the script share structs and arrays with no marshalling, and a pointer from either side means the same thing.
2. **A C API** (`texel.h`): `tx_open`, `tx_load(source or file)`, `tx_call(fn, args)`, `tx_retain/tx_release` for objects
   the host keeps, and `tx_register(name, fnptr, signature)`. Because texel is typed, a registered C function is declared
   once with its signature (or imported from its header with `import c`), no push/pop stack as in Lua.
3. **Speed:** replace the tree walker with a compact register bytecode in C with untagged 8-byte slots (types are known
   statically, so no tags and no table lookups), directly threaded. I expect Lua-class speed, but that is an estimate.
4. **Two tiers, which Lua does not have:** hot modules compile ahead to a shared library (`@export`, already working) and
   the host loads them next to interpreted scripts; both share the layout from step 1.
5. **Small targets:** the host needs the interpreter as plain C, which means the self-hosted compiler (or a hand-written
   C core) rather than the Nim bootstrap. An embedded build would drop libffi and the parser, and load precompiled bytecode.

## A C JIT (TinyCC, via cjit) and the interpreter

cjit (a project on GitHub) is a front end over TinyCC's `libtcc`: compile C text to memory, add host symbols, run.
Measured here (x86-64 Linux, TinyCC built standalone from cjit's vendored copy, one run each):

|                                                  | gcc -O0         | gcc -O2     | TinyCC           |
|--------------------------------------------------|-----------------|-------------|------------------|
| compile texel's C for `13_ownership` (330 lines) | 137 ms          | 267 ms      | **9 ms**         |
| run `fib(30)`                                    | 29 ms           | folded away | 25 ms            |
| texel interpreter, same `fib(30)`                | 2.2 s           |             |                  |
| `class_list_free` (a million allocations)        | compiled 0.16 s |             | interpreter 24 s |

71 test programs built with TinyCC gave the same output as the interpreter (the one that differed was the interpreter
timing out). Not tested: other CPUs, Windows/macOS, the in-process `libtcc` calls (`tcc_add_symbol`, `tcc_relocate`).

**Measured again, December 2026** (full table, 13 programs and the costs behind it: `BENCHMARKS.md`; the interpreter is now the one written in texel; `fib(32)`, one run each, this machine):
Lua 5.4 0.38 s, LuaJIT 0.23 s, **texel `--jit` 0.09 s** (compile and run), texel compiled to C 0.25 s with the gcc compile, **texel
`--interp` 10.5 s** (28x slower than Lua). Start-up: interpreter 0 s, JIT 0.03 s, gcc 0.16 s. A sieve of 2,000,000 and `fib(32)` together:
0.20 s jitted, 17 s interpreted. The interpreter is the slow tier, and it is not slow because of the types: values are untagged
fixed-width machine words in C's layout in every tier (what LuaJIT gets from its C types, texel's static types give everywhere), so
there is no boxing or dispatch on type to remove. It is slow because it is a tree walker over the IR, not tuned yet. Two ways to
make interactive work on big projects fast, and they are not exclusive: (1) make the JIT the working tier for loaded project code
(TinyCC compiles in milliseconds, runs at C -O0 speed, and a function recompiled in memory replaces the old one, which is how Lisp and
Smalltalk systems are edited live), keeping the interpreter for stepping, `eval`, and where TinyCC cannot run (wasm, iOS, embedded);
(2) replace the tree walker with the register bytecode planned above. Mixing tiers works because they share one memory layout.

**Where a JIT shines**
- *Macros and the REPL:* compiling a macro driver or a REPL input takes ~10 ms in-process and needs no installed C
  compiler (the main problem on Windows).
- *C interop in the interpreter:* `static inline` functions and macros from headers have no symbol, so libffi cannot call
  them; a small C shim compiled in memory can. Callbacks could use `tcc_add_symbol` instead of libffi closures.
- *A fast tier:* hot code compiled to C and loaded in-process runs ~100x faster than the tree walker, sharing C layout.
- *Live editing:* recompile one function and replace it in the running process (the Smalltalk-like idea).

**What it costs**
- TinyCC does not optimise: expect about `gcc -O0`. Release builds stay on gcc/clang.
- LGPL-2.1: link it dynamically or ship it as a separate library; static embedding has conditions.
- Not available where JIT is forbidden (iOS, some hardened systems) or where it has no backend (wasm); TinyCC targets
  x86-64, i386, arm, arm64, riscv64. The tree-walking interpreter stays as the portable fallback.
- No sanitizers or good diagnostics; keep gcc/clang for `--sanitize` and `texelc same`.

**Other JITs:** *libgccjit* is GCC as a library with a full optimiser, but it takes its own IR API (not C text, as far
as I know), is large and slow to compile with, so it would be a second backend, not a reuse of ours. *Clang/LLVM
in-process* (what jank does) compiles real C and C++ with -O2 but weighs hundreds of MB and takes much longer per
compile; it is the right tool only for the C++-template interop we postponed.

**Proposal:** an optional `compileC(source, symbols)` provider with two implementations, TinyCC (in-process, if its
library is present) and the system `cc` (as today). The REPL and macros use the fastest available; the interpreter stays
for platforms without either. Decided (2026-12-21): yes, as an optional provider loaded at run time (`--jit`, `tools/build-libtcc.sh`), never embedded or linked; the language must behave identically compiled, interpreted and jitted, and the test corpus runs all three.

## Syntax decisions (December 2026, after comparing real programs side by side)

- **Declarations stay name first with a colon:** `fn open(path: str, mode: str = "r"): Result[File, IoError]`, `var n: int = 0`. Type-first (C) and
  colon-less (Go) were written out for a whole program and rejected: the colon version reads cleaner, generics read in order (`fn first[T](a: array[T]): T`),
  the type is the optional part so it comes last, and a call with named arguments looks like the declaration. `fn` stays (lambdas need it too).
- **Comments stay `#` and `#[ ... ]#`.** No `//` and `/* */`: a second spelling of the same thing is more to parse, to format and to get wrong,
  and the core must stay small enough to carry a transpiler, an interpreter and later other backends.
- **Wanted, not built yet:** optional `{ }` blocks and `;` mixed freely with indentation (the plan and its rules are in the drafts this was
  decided from: braces replace only the block delimiter, a newline still ends a statement, `;` joins statements on one line, one-line `match`
  arms are separated by `;`). They change the parser only; the tree, the checker and every backend stay as they are.
- **Open:** `@tag` against `when` blocks with `else` (plus a signature contract across variants), doc comments `##`, `elif`, the leading `|` of a match arm.

## C++ interop (plan, December 2026)

**Goal:** use C++ libraries from texel about as easily as C ones, in compiled programs and in the REPL. The output of the compiler stays C.

**Why texel cannot call C++ directly:** there is no stable C++ ABI (names are mangled differently by compiler and OS; classes with destructors are
passed by hidden pointer), a template has no symbol until somebody instantiates it, and exceptions cannot cross a C boundary. Today the importer
reads headers as C (`-x c -std=c11`, `selfhost/cimport.texel`), so a header that includes `<string>` fails at once.

**Approach: generate glue, call it as C.** Read the C++ header with libclang in C++ mode and write
1. a `.cpp` of `extern "C"` wrappers (constructor, destructor, each method and function, one wrapper per overload and per default-argument form),
   built by the C++ compiler that built the library, and
2. a C header for those wrappers, which texel imports exactly like a C header.
Only the C boundary touches texel, so `std::string` and the C++ standard library never cross into texel code.

**Proved by hand (scratch test, December 2026):** a namespaced class with a constructor that throws, a destructor, a method returning `std::string` and a
function with a default argument, wrapped in 20 lines of glue, built with `g++ -shared`, and used from a texel class whose `drop` calls the C++
destructor and whose constructor error comes back as a `Result`. Same output compiled (`--safe`, clean) and under `--interp`.

**What the generator should map**
- Free functions and namespaces (a namespace becomes a texel module prefix), overloads, default arguments, enum classes.
- Classes: constructors, destructor (the texel wrapper's `drop`), methods, `const`, references (as pointers), static members; by-value
  C++ objects live on the heap behind the wrapper.
- Exceptions: every wrapper catches and returns an error, which the texel side sees as `Result` (fits "errors are values").
- `std::string` (copied in and out), `std::vector<T>`, `std::optional<T>` and other templates **for the instantiations the program names**
  (`import cpp "x.hpp" use vector[int]`): the glue contains the explicit instantiation.
- Virtual methods: calling works; overriding from texel (a generated C++ subclass that forwards to function pointers) comes later.

**Not planned:** general templates and expression-template libraries (Eigen, Boost), SFINAE, ADL tricks, multiple inheritance, move-only semantics beyond
what a wrapper can hide. Truly general C++ in a REPL means embedding clang as a JIT (Cling, CppInterOp, what jank does): a different weight class
(a large LLVM dependency), possible later as an optional provider like TinyCC, never required.

**REPL and interpreter:** the interpreter calls C through libffi, so the glue must be a shared library first. First import of a header costs a C++
compile (seconds); the result is cached by header content, so later runs are instant. A C++ compiler must be installed (TinyCC cannot compile C++).

**Texel libraries used from C++:** the C export already works (the generated header has `extern "C"` guards). For comfort, a later generated
**header-only C++ facade** over the C handles: classes as RAII wrappers (texel's reference counts fit a smart pointer), modules as namespaces,
`Result` as `std::expected` or an exception, `str` as `std::string_view`. No need to transpile texel to C++.

**First real tests:** Dear ImGui (cimgui is a generated C binding to compare against) and Box2D 2.4.
