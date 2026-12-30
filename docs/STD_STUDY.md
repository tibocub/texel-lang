# What texel's standard library should be: a study

**Status: research and proposals. Nothing here is built, and nothing is decided until the "Decisions" section at the end is answered.**
Written 2026-12-28. Every number marked *measured* was taken on this machine from the installed toolchain
(Go 1.26.11, Python 3.15.3, Zig 0.16.0, Rust's `library/` sources, Nim and Pony from `~/Code`). Everything marked *web* comes from a
search result and is a secondary source: the links are at the end. Everything marked *run* is a command I ran against `build/texelc`.

## 1. Why the well-liked standard libraries are liked

### What the six look like (measured)

| Language   | Shape                                                                                                     | Size                                                                                                        | Notes                                                                                                                                                                                               |
|------------|-----------------------------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Go**     | broad ("batteries"): `net`, `crypto`, `encoding`, `os`, `testing`, `regexp`, `time`, `html`, `image`, ... | about 545,000 lines, 48 top-level packages (not counting `cmd`, `runtime`, `syscall`, `internal`, `vendor`) | the library is also the toolchain: `go test`, `go vet`, `gofmt`, `go doc` read it                                                                                                                   |
| **Python** | broadest                                                                                                  | 135,000 lines in 189 top-level modules and packages                                                         | none of the 26 "dead battery" modules I looked for (`cgi`, `telnetlib`, `imp`, `asyncore`, `distutils`, `crypt`, `audioop`, ...) is still in 3.15: they were removed (*web*: PEP 594)               |
| **Rust**   | thin on purpose: `core` (169k lines, no OS), `alloc` (61k), `std` (157k)                                  | 387,000 lines in three layers                                                                               | no regex, no random numbers, no async runtime, no serialization, no HTTP: crates provide them (*web*: the Rust blog calls the small std deliberate; the stability promise makes mistakes permanent) |
| **Zig**    | medium, and it is also the build system's library                                                         | 433,000 lines, 99 top-level entries                                                                         | 0.16 moved all I/O and concurrency behind one `Io` interface (section 4)                                                                                                                            |
| **Odin**   | `base` (the runtime), `core` (the library), `vendor` (bindings to SDL, raylib, ...)                       | not measured (no local copy)                                                                                | *web*: `core` may never import `vendor`; vendor inclusion needs "widely useable", "little maintenance" and the maintainer's taste                                                                   |
| **Nim**    | `system`, `pure` (88 entries), `std` (52), `wrappers`                                                     | not measured                                                                                                | wrappers (pcre, openssl, linenoise, tinycc) are thin bindings to C, kept apart from the portable library                                                                                            |

### What people actually praise, and what they pay for it

1. **One obvious way to do the common thing, in the box.** Go: `net/http`, `encoding/json`, `testing`, `flag`. Python: `argparse`, `json`,
   `pathlib`, `subprocess`, `sqlite3`. The reason is not size but that the first hour of a project needs no choices. Cost: the box must
   be maintained forever.
2. **Small interfaces that everything shares.** Go's `io.Reader`/`io.Writer`, Rust's `Read`/`Write`/`Iterator`/`Display`,
   Zig's `Io.Reader`/`Io.Writer`. A file, a socket, a compressed stream and a test buffer are the same thing to the code that reads
   them. texel has this in `std/stream` (`Source[T]`, `Sink[T]`, `Stream[T]`); `fs`, `net` and `process` already plug into it.
3. **Errors are values, in one shape.** Rust's `Result` with `?`, Go's `error`. texel: `Result` with `?` (prelude), and an `IoError` with a
   portable `ErrorKind` plus the raw OS code (`std/fs`).
4. **The standard library is also the documentation and the test of the language.** Go's and Python's libraries are the examples people copy.
   texel's `##` doc comments and `texelc test --doc` serve this; the doc tool is itself a std module.
5. **A stability promise** (Go 1 compatibility: "boring releases", *web*) is a large part of why Go's library is trusted. The cost is that
   mistakes stay: Rust says this is why `rand` is outside std.
6. **A way to retire things.** Python kept modules such as `cgi` and `telnetlib` for decades and then removed a long list in one PEP (594, accepted 2022; the
   modules are gone from 3.15, measured above): the lesson is not "do not be big" but "decide at admission how a module will leave".
7. **Allocation is visible, or at least controllable.** Zig passes an allocator; Odin carries `context.allocator` and
   `context.temp_allocator` implicitly (*web*), which lets a caller redirect a library's allocations, and which critics call hidden. texel's
   reference counting makes this largely moot for ordinary code; `arena` and `@nogc` are the controls where it matters.
8. **Layering.** Rust's `core` / `alloc` / `std` and Odin's `base` / `core` / `vendor` let one code base run from a microcontroller to a
   server: the lower layer never needs the upper.

What the loved libraries do **not** do: they do not wrap every C function (Go's `syscall`, Rust's `libc` crate and Odin's `vendor` are
separate from the portable library), and they do not hide the platform: `std::os::unix`, `os.Stat` fields per OS, `std.posix` all exist.

## 2. texel's starting point (measured)

texel's `std/` is **31 modules, 9,011 lines**, plus a prelude of 496 lines that is always imported. It exists because the self-hosted
compiler needed it; that is also its bias.

| Area           | What there is                                                                                                                      | Where                                                          |
|----------------|------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------|
| language-level | `Result`, `Option`, `Map`, `Set`, `Slice`, `Gen`, tuples, array helpers (`map`, `filter`, `fold`, `sort`, ...)                     | `prelude`                                                      |
| text           | `str` methods, `StringBuilder`, UTF-8, float printing and parsing, ANSI colours, terminal and raw-mode input, line editing         | `str`, `utf8`, `fmt`, `colors`, `terminal`, `term`, `readline` |
| files and OS   | files, directories, links, permissions, temp files, atomic write; paths; environment, `run`, `capture`; child processes with pipes | `fs` (1,168 lines), `path`, `os`, `process`                    |
| time           | wall clock, sleep, civil dates                                                                                                     | `time`, `date`                                                 |
| concurrency    | tasks, channels, threads, mailboxes, `Stream`                                                                                      | `task`, `thread`, `stream`                                     |
| network        | TCP client and server                                                                                                              | `net`                                                          |
| data formats   | JSON, Markdown (to HTML, text, man page, Markdown)                                                                                 | `json`, `markdown`                                             |
| tooling        | CLI parsing, test suite helper, build scripts, doc generator, LSP server, REPL, AST access                                         | `cli`, `testing`, `build`, `doc`, `lsp`, `repl`, `ast`         |
| memory         | arenas, GC control                                                                                                                 | `arena`, `gc`                                                  |
| numbers        | `sqrt pow sin cos floor ceil`, `min max abs`, PCG random numbers                                                                   | `math`, `random`                                               |

Not there (I searched `std/` for each): base64 or hex, any hash or checksum (SHA, CRC), a secure random source, regular expressions,
compression, HTTP or TLS, a log facility, time zones, a monotonic clock, memory mapping, dynamic loading, a mutex type
(threads share nothing today, so none is needed), `Deque`, `Heap`, an ordered map, a bit set, number formatting with width and
precision (`fmt` has only float printing and parsing), URL parsing, CSV or TOML, UUIDs.

Three small things I ran into while testing, each a design question and not a bug:
- `x.sqrt()` on an `f64` fails until you `import std/math`; `word.len` fails until you `import std/str`. The error message says
  what to import. Whether text and number methods should be in the prelude is a policy choice (section 6, D3).
- It is `to_upper`, `to_lower`, `to_upper_char` (ASCII only), and `std/str` has no Unicode case mapping.
- `random` is a PCG generator seeded from the clock: fine for games and tests, not for keys.

## 3. The two questions for texel's std

The first is the usual one: **what do programmers need that C's library does not give them?** The second is texel's own:
**what can the language do better than a library when it sits on top of C?**

### 3.1 What C's library makes awkward, and what texel already does about it

| In C                                                                                       | texel today                                                                                  | Left to do                                                                  |
|--------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------|
| strings are `char*` and a length you track                                                 | `str` (pointer + length, counted), `StringBuilder`, `c_str(s)` and `s.ptr` at the C boundary | Unicode-aware case mapping and width; `str` across `@export` (3.3)          |
| `printf` formats are checked by the compiler only with extensions                          | `c-format` check on imported `printf`-likes; `"#{x}"` interpolation                          | number formatting with width, precision, base: one small `fmt` function set |
| no growable array, no map                                                                  | `array[T]`, `Map`, `Set` in the prelude                                                      | `Deque`, `Heap`, ordered map, bit set                                       |
| `malloc` and `free` pairs                                                                  | classes, arrays and strings free themselves; `arena`; `alloc`/`free` only in `unsafe`        | nothing                                                                     |
| errors are `-1` and `errno`                                                                | `Result` and `IoError` with portable `ErrorKind`                                             | keep the rule in every new module                                           |
| `FILE*` is blocking, text/binary differs on Windows                                        | `std/fs` gives `read_file`, `open`, streams, 64-bit offsets (fixed this month)               | none                                                                        |
| portable threads only in C11 `<threads.h>` (optional, absent for years on macOS and mingw) | `spawn_thread` over pthreads/Win32                                                           | the wasm story (section 4)                                                  |
| `time()` is seconds; `strftime` is locale-dependent                                        | `now_ms`, `Date`                                                                             | monotonic clock, time zones, formatting                                     |
| no path type; `/` versus `\`                                                               | `std/path`                                                                                   | none                                                                        |
| no `argv` parser                                                                           | `std/cli`                                                                                    | none                                                                        |
| no test framework, no benchmark harness                                                    | `std/testing`, `texelc test`, `--doc`                                                        | a benchmark helper                                                          |

### 3.2 What cross-platform code lacks that texel could supply

These are the things every C project re-invents or pulls a different library for. For each, the useful question is whether texel
**implements** it (portable, same results on every target), **binds** it (a thin `import c` of an established library), or
**leaves it out**.

| Need                                    | Suggestion                                                                        | Reason                                                           |
|-----------------------------------------|-----------------------------------------------------------------------------------|------------------------------------------------------------------|
| base64, hex, URL escaping, UUID         | implement, small                                                                  | 100 to 200 lines each; no good single C answer                   |
| SHA-256, CRC32, a fast non-crypto hash  | implement                                                                         | short, well specified, easy to test against known vectors        |
| secure random bytes                     | wrap the OS (`getrandom`, `arc4random_buf`, `BCryptGenRandom`)                    | the OS is the only right source; about 40 lines per OS           |
| compression (deflate/gzip)              | bind zlib                                                                         | large, subtle, and a C library every system has                  |
| regular expressions                     | implement a small, linear-time engine or bind PCRE2/RE2; **decide, do not start** | big either way; the choice sets the semantics                    |
| TLS                                     | bind (OpenSSL/BearSSL/mbedTLS); never implement                                   | security-critical                                                |
| HTTP client and server                  | implement on `net` for HTTP/1.1; TLS by binding                                   | the common need, and texel already has the sockets and tasks     |
| SQLite                                  | bind (`vendor`-like), keep it out of the portable layer                           | tests already import it                                          |
| JSON, Markdown                          | have; add TOML or CSV only on demand                                              |                                                                  |
| logging                                 | implement, ~100 lines: levels, a sink, structured fields                          | every program ends up with one                                   |
| time zones                              | bind the system's `tzdata` where it exists; otherwise UTC only                    | embedding tzdata is a maintenance trap                           |
| async I/O backend (epoll, kqueue, IOCP) | already in `std/net` and `std/task`; keep it internal                             | libuv's job, without libuv                                       |
| GUI, audio, graphics                    | **not in std**: official `vendor`-style bindings (SDL, raylib)                    | Odin's rule: bindings are maintained, never imported by the core |

### 3.3 The C boundary, tested (run)

The requirement is that texel is useful with **nothing** from its std, and that a C code base can contain texel as easily as the
reverse. I tried both directions this session.

**texel code that imports only C** (`import c "stdio.h"`, `import c "string.h"`, one call each): builds, runs, prints the right line.
The program is 14,128 bytes; the generated C is 154 lines plus `rt.h` (1,754 lines). So "texel without std" is real. What cannot be
left out is `rt.h`, the small runtime for counted strings, arrays and checks.

**texel code used from C**, two ways:
1. `texelc build --lib geo.texel -o libgeo.so` wrote the library and `geo.h`. A plain `cc main.c -L. -lgeo` linked and ran, printing
   the right numbers. The library exports exactly the four symbols that were marked `@export` (checked with `nm -D`); the header
   has `extern "C"` guards so C++ can include it.
2. **Vendoring:** `texelc emit-c --lib geo.texel` printed 715 lines of C. With `rt.h` copied next to it, `cc -c` built it,
   `ar` made a static library, and `cc main.c geo_gen.o -lm` linked and ran. No texelc is needed to build that. This is the
   route a CMake or Makefile project would take: check in the generated `.c`, `rt.h` and `geo.h`. (I did not check whether `emit-c --lib`
   also writes the header; `build --lib` did.)

Gaps this showed, none fatal, all about **coherence with the C world**:

| #  | Finding                                                                                                                                                                                     | Why it matters                                                                                                                                                 |
|----|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------|
| G1 | `@export` on a `struct` fails with "attributes on this declaration is not supported by the compiler yet" (the docs say function or class)                                                   | a C caller cannot receive a plain value like `Pt{x,y}`; the message should say "export a class or pass the fields"                                             |
| G2 | an exported function cannot take or return `str` ("str is not a C type yet")                                                                                                                | the most common type in the language cannot cross the boundary; a `(const char*, size_t)` pair or a `texel_str` struct in `geo.h` would fix it                 |
| G3 | exported names are not prefixed: `norm`, `acc_new` go straight into the C symbol table                                                                                                      | two texel libraries, or one texel library and any C library, can collide; a default prefix from the file name (`geo_norm`) with an opt-out is the usual answer |
| G4 | `build --lib` writes a shared library only, named exactly by `-o` (`geo`, not `libgeo.so`); no static library, no `pkg-config` file, no CMake `find_package` or `add_custom_command` recipe | a C project has to know the steps; I used `ar` by hand                                                                                                         |
| G5 | there is no documented story for the runtime: two texel libraries in one C program each carry `rt.h` state (leak counter, string stack)                                                     | for a vendored build this is probably fine; for two `.so` files it needs a check                                                                               |
| G6 | the generated header has no texel version or ABI marker                                                                                                                                     | a header and library from different texelc versions would fail in confusing ways                                                                               |

## 4. Async, threads and wasm: what Zig 0.16 teaches

Zig's `std.Io.zig` (read in full: `/usr/lib/zig/std/Io.zig`) is one cross-platform interface for files, network, processes, time,
randomness, async, queues, mutexes and futexes; the program passes an `Io` value around the way it passes an allocator. Implementations
shipped: `Threaded`, and experimental `Uring`, `Kqueue`, `Dispatch` (macOS) built on fibers.

The idea worth taking is a **distinction in two words**:

- `io.async(f, args)`: *may* run `f` at once, before it returns; it is only guaranteed to be done by `await`. Always succeeds.
- `io.concurrent(f, args)`: *must* give `f` its own unit of concurrency, or fail with `error.ConcurrencyUnavailable`
  ("due to the Io implementation not supporting concurrency").

So code says what it needs. A program that merely overlaps independent work uses `async` and runs, correctly, on a one-thread target
such as wasm without SharedArrayBuffer. A program whose two halves **wait on each other** uses `concurrent` and gets an error
instead of a silent deadlock (*web*: the Zig PR for `-fsingle-threaded` says the same: no concurrency and no cancellation there).

**Where texel stands** (`docs/CONCURRENCY.md`): `spawn` makes a cooperative task on its own stack (always available where fibers
switch: native, Windows, emscripten wasm); `spawn_thread` makes a real thread. On wasm without SharedArrayBuffer, `spawn_thread`
"runs its work at once": that is Zig's `async` behaviour, but it happens **silently** for a call that was meant as `concurrent`.
A worker that waits for a message from its parent would then wait forever. I have not built that case to see it hang; it follows from
the documented behaviour.

Suggestions, in order of value:
1. Keep tasks as the default (no `async` keyword, no function colouring, already built) and keep threads for parallelism, as now.
2. Make the degrade **visible**: `thread_available()` (or `spawn_thread` returning a `Result` with an `Unavailable` error) so code can
   choose, and say in the docs which targets run threads (native yes; wasm only with `-pthread` and a cross-origin-isolated page).
3. Do **not** copy the "pass an `Io` everywhere" half. It is how Zig keeps the allocator and the I/O backend swappable without
   globals; texel has globals and a runtime, and an extra argument on every file call would make code longer for a benefit most
   programs never use. What is worth keeping is that `std/fs`, `std/net` and `std/process` already sit on one interface (`stream`),
   so a test can pass a fake source.
4. Say plainly that bare-metal targets get tasks and `arena` but no `std/fs` or `std/net`, by tags (`@posix`, `@windows`, `@wasm` already
   select bodies in `std/fs`), and test that a program using only `prelude`, `str`, `fmt` and `arena` builds on a target with no OS.

## 5. Principles proposed for texel's std

These are the rules I would write at the top of `std/README`. Each answers a failure seen in section 1.

1. **std is optional.** A texel program can use only `import c`, and every module of std is written in terms of public language
   features and `import c` (plus the small `rt_call` hooks). No module is magic. (Verified in 3.3 for stdio and string.)
2. **Three layers, imports go one way.** `prelude` (always there, no OS: `Result`, `Option`, `array`, `Map`, `str` basics)
   → `std` (portable, **same observable behaviour on every target**, or the difference is spelled with a tag and documented)
   → `vendor` (official, thin `import c` bindings for sqlite, zlib, a TLS library, SDL; std never imports vendor).
3. **Admission needs four yeses:** the texel tools or most programs need it; it behaves the same everywhere (or the difference is
   explicit); it is small enough to keep correct; it is not a 20-line wrapper a program can write over an `import c` it already has.
   A module that fails the last test is a documented *recipe*, not a module.
4. **Admission also needs an exit.** A new module starts `@experimental` for at least one release (documented, may change); once
   stable it follows a compatibility promise like Go 1's; a module that is superseded is deprecated for two releases and then removed,
   as Python finally did.
5. **One shape for failure:** `Result[T, E]`, errors with a portable `kind` and the raw OS code, messages that name the operation and
   the path. Never a bare `-1`.
6. **Memory is visible where it matters.** Anything that allocates in a loop has an arena or in-place variant, and `@nogc` code can
   tell which std functions it may call (`check --unsafe-report` style listing).
7. **The C ABI is a first-class output.** Everything in std that is useful to a C program has an `@export`-able form without
   conversions the caller must guess (this is G2). The generated header carries a version.
8. **The tests are the matrix.** A std module is not done until it passes `tests/programs` on gcc, clang, the interpreter, the JIT,
   wine, and (opt in) emscripten, the `zig cc` targets and the FreeBSD VM; the `tests/cross.sh` and `tests/freebsd.sh` runs exist for this.

## 6. Decisions needed

**D1. Admission rules (section 5, items 2 to 4).** Do you want the three layers, the "four yeses" and a compatibility promise written
into a `std/README` now, even before 1.0? *My recommendation: yes; they cost nothing today and are painful to add after users arrive.*

**D2. What to build first.** *My recommendation, smallest and most useful first:* (a) the C-boundary fixes G1 to G4 (`str` across
`@export`, a name prefix, a static library and a `pkg-config`/CMake recipe in `docs/`), because that is where "coherent with the C
ecosystem" is won or lost; (b) `base64`/`hex`, a hash module (SHA-256, CRC32), secure random, and `log`; (c) number formatting
and the missing containers; (d) HTTP/1.1 on `net`; (e) bind zlib and sqlite under `vendor`. Regex and time zones wait for a decision.

**D3. Should `str` and number methods be in the prelude?** Today `.len` and `.sqrt()` need an import and the error says which.
Pros of the import: the prelude stays tiny and C-like, a program shows what it uses. Cons: the first thing a new user types fails.
*My recommendation: put the ~20 most used `str` methods and `sqrt/min/max/abs` in the prelude, keep the rest opt-in.*

**D4. Threads on wasm.** Make `spawn_thread` report unavailability (section 4, item 2) instead of running at once?
*Recommended: yes, as a `Result`, with a one-line way to say "run it here if there are no threads".*

**D5. Regex.** Implement a small linear-time engine in texel (no backtracking, so no catastrophic patterns, portable to wasm), or bind
PCRE2 (full syntax, one more C dependency, not in wasm)? *No recommendation without knowing which programs you picture writing.*

## 7. Follow-up (2026-12-28): bloat, packages, swappable std, and the decisions so far

### 7.1 Measured: what importing std costs today

| program                                | generated C | functions | binary (`-O2`) | same C with `-ffunction-sections -Wl,--gc-sections` |
|----------------------------------------|------------:|----------:|---------------:|----------------------------------------------------:|
| `print("hi")`                          | 151 lines   | 15        | 14,128 B       |                                                     |
| `import std/str`, one call             | 644         | 52        | 28,776 B       |                                                     |
| `import std/json`, nothing used        | 2,783       | 125       | 90,088 B       | 12,696 B                                            |
| `import std/fs`, nothing used          | 3,120       | 160       | 108,720 B      |                                                     |
| ten std modules imported, nothing used | 17,581      | 682       | 405,552 B      | **34,024 B** (23,712 B with `-Os` and `strip`)      |

- **texel has no dead-code removal today:** importing a module emits all of it, used or not. The C toolchain can remove it for the binary
  (about 12 times smaller), but `cc` still parses all 17,581 lines (build time 0.13 s for hello, 0.64 s with ten modules, with a warm cache), and a
  C project that vendors the generated `.c` gets all of it.
- **The fix is small and belongs in the compiler, not in the packaging:** texelc has the whole program as IR, so it can emit only what `main`
  (or the `@export`s of a library) can reach. That also gives the C vendoring flow (section 3.3) clean output. Until then, passing the two
  flags above to the C compiler gets most of the binary-size benefit.
- **Prelude cost (decision D3):** a function defined by the program wins over the std one of the same name, with no error and no ambiguity
  (`fn length(self: str)` next to `import std/str` printed 42; a plain `fn length(s: str)` and the method `.len` coexist). So putting `str` and
  `math` methods in the prelude would cost build time only (about 500 lines of C for `str`), and tree-shaking removes that. It would not stop
  anyone writing manual-memory, C-style code: `@nogc` rejects allocating functions per function whether or not they are in the prelude.

### 7.2 The contact surface between std and the C world (measured)

All of `std/` reaches below the language through **25 distinct `rt_call`s and 2 `rt_ptr`s**: 12 for sockets and the task poller (`tx_net_*`),
6 for the Windows console and files (`tx_win_*`), 3 for thread mailboxes, `tx_fib_new` (the fiber switch), `tx_errno`/`tx_clear_errno`, `tx_collect_now`.
Everything else is plain C headers imported by the module (`stdio`, `stdlib`, `string`, `unistd`, `poll`, `termios`, `dirent`, `fcntl`, `errno`, ...).

That is a small, countable seam. It is what a C host would replace to wire texel's waiting, threads or allocation to its own: see 7.4.

### 7.3 A reality check on the priorities (from `docs/BENCHMARKS.md`)

On 13 benchmarks (2012 laptop, C = `gcc -O2`): **compiled texel is 1.0x to 3.2x C** (Nim 0.5x to 2.3x). The **JIT tier is 2.3x to 25.9x C**, slower than LuaJIT
(1.1x to 11.3x) on all 13. The JIT compiles the generated C with TinyCC, which does no optimization, so this gap comes from the code generator and
not from the standard library or the size of the language: texel's types are static, so there are no type guards to emit, and the runtime checks
(bounds, overflow) are the same ones in the compiled column. Peak memory in the compiled column equals C's for most programs (`strings` and `lexer` use about twice as much); the JIT adds about 5 MB
to small programs (7 MB against 2) and `nbody` reaches 64 MB against 2. Matching optimized LuaJIT therefore needs a better JIT back end (an optimizing compiler for hot functions, or an IR-level
optimizer feeding TinyCC); it is independent of where the std lives. Std size affects the binary and build time (7.1), which is also a priority, but not speed.

### 7.4 Three ways to ship the library, and how they relate to the priorities

|                                         | A. A broad std                 | B. Bare's way: a small core, one package per module                    | C. Rings (my suggestion to study)                                                                                                                     |
|-----------------------------------------|--------------------------------|------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------|
| shape                                   | Go and Python                  | `bare-fs`, `bare-crypto`, ... each versioned and installed per project | a **core** (language, prelude, `rt.h`), an **official collection** shipped with the compiler but built as separate packages, **third-party** packages |
| speed and size                          | same, once tree-shaking exists | same                                                                   | same                                                                                                                                                  |
| a project needs only what it uses       | by tree-shaking                | by installing                                                          | by tree-shaking and by naming the packages                                                                                                            |
| offline, no setup                       | yes                            | no (needs the manager first)                                           | yes (the official collection ships with the compiler)                                                                                                 |
| two versions of one module in one build | no                             | yes (Bare's stated reason)                                             | yes, for third-party; no for the collection                                                                                                           |
| who maintains                           | the language team, everything  | the language team, plus separate release cadence                       | the language team for the collection; anyone else beyond                                                                                              |
| fit with "bare-bone"                    | grows the repo                 | keeps the core smallest                                                | keeps the core smallest, with a curated set                                                                                                           |

What would be needed for B or C: a **package manager**. You have built one: `~/Code/vpm` (Lua; signed index, lockfile, sandboxed C builds, publish flow, as of
2026-11-23). The shape of the problem is the same, so the design experience carries over even if the code does not. Keep three things separate
(they are easy to blur, and conan and vcpkg only address the third):
1. **texel packages:** source, content-hashed, pinned by a lockfile, vendored into the project. Nothing needs to be built by the manager.
2. **Native dependencies:** a package states what C it needs (a pkg-config name, a vcpkg port, a conan reference, or "a header on the include path");
   the build uses whichever is present. `std/build` already finds system libraries with `pkg-config` (`Builder.system_lib`).
3. **Generated C for C users:** a package can be published as its `emit-c --lib` output plus `rt.h` and its header (section 3.3), so a C project
   needs neither texelc nor the manager.

Making texel packages **be** conan or vcpkg packages would tie their format to tools built for C++ binary recipes; consuming them as native
dependencies (item 2) and publishing to them as generated C (item 3) gets the interoperability without that coupling.

### 7.5 Making std swappable for C hosts

The wish: texel code embedded in a C program that already has an async library (or allocator, or I/O layer) can use that instead of texel's.
Three mechanisms, from least to most invasive; they can be combined:

1. **A host table.** The 25 `rt_call`s become a table of function pointers with a default (as SQLite lets a host replace its allocator, mutex and
   VFS, and as Lua takes a `lua_Alloc` and lets the host open only the libraries it wants). A C host sets its own `wait_fd`, `sleep`, `spawn`, `alloc`
   before starting texel code. Cost: an indirect call on the waiting and allocating paths, none in ordinary code.
2. **Module replacement at build time:** `texelc build --use std/task=my_task.texel`, with a check that the replacement exports the same signatures
   (a `texelc conforms` command). The loader already resolves `std/...` by path (`TEXEL_STD` swaps the whole directory today), so this is a per-module version of an
   existing feature.
3. **Write std modules as thin layers over `import c` where possible,** so that replacing a module is replacing a header. `std/fs` already works this way.

Interfaces (`stream.Source` and `Sink`) are the seam for data, and the host table is the seam for waiting and allocation; the first exists, the second is
the 25 calls listed above.

### 7.6 Decisions recorded

|    | Decision                                                                                                                                                                                                                                                                                                                      |
|----|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| D1 | Written, as a contract across **targets** and not across versions: `docs/STD_TARGETS.md`. No version promise.                                                                                                                                                                                                                 |
| D2 | The build order is **agreed** as the list in D2 of section 6 (C-boundary fixes G1 to G4 first), with these additions from this section: tree-shaking in texelc (7.1), the `# Targets` paragraphs (STD_TARGETS.md), a package-manager design study (7.4) and the host table (7.5). Not yet in `README.md`; that file is yours. |
| D3 | Measured (7.1): costs build time only, and tree-shaking removes it; user definitions win over std names. **Still open**, to be decided with the manual-memory check in mind.                                                                                                                                                  |
| D4 | Explained in the reply to this section; **open**.                                                                                                                                                                                                                                                                             |
| D5 | Regex is on the list and gets its own study of the best-loved engines (RE2, PCRE2, Rust `regex`, Go `regexp`, Python `re`, Lua patterns, PEG-based ones such as LPeg and Raku grammars, JS) **before** any design. Not started.                                                                                               |

## Sources

Measured locally: `/usr/lib/golang/src`, `/home/tibo/.local/homebrew/opt/python@3.15/lib/python3.15`, `/usr/lib/zig/std` (read `Io.zig`),
`~/.rustup` toolchain `library/`, `~/Code/nim-lang/lib`, `~/Code/ponyc/packages`; `build/texelc` for every "run" item.
Web (secondary; opinions and summaries, checked only for what they say, not independently):
- Odin: [package index](https://pkg.odin-lang.org/), [FAQ](https://odin-lang.org/docs/faq), [forum: more batteries?](https://forum.odin-lang.org/t/will-odin-include-more-batteries-in-the-future/2167), [context system](https://gingerbill.org/article/2025/12/15/odins-most-misunderstood-feature-context)
- Python: [PEP 594](https://peps.python.org/pep-0594), [LWN: "dead" batteries](https://lwn.net/SubscriberLink/790677/315e7e360485bea1)
- Rust: [libs aspirations](https://blog.rust-lang.org/inside-rust/2022/04/20/libs-aspirations/), [libz blitz](https://blog.rust-lang.org/2017/05/05/libz-blitz/), [what is the purpose of std?](https://internals.rust-lang.org/t/what-is-the-purpose-of-std/22436)
- Go: [Go 1 compatibility](https://go.dev/doc/go1compat), [Go blog: compat](https://go.dev/blog/compat)
- Zig: [0.16.0 release notes](https://ziglang.org/download/0.16.0/release-notes.html), [Andrew Kelley: Zig's new async I/O](https://andrewkelley.me/post/zig-new-async-io-text-version.html)
- Bare: [bare.pears.com](https://bare.pears.com/), [Pears: Bare modules](https://docs.pears.com/reference/modules/bare-modules/), [holepunchto/bare](https://github.com/holepunchto/bare)
