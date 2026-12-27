# texel-lang

A high-level language that can be both interpreted and transpiled to C.

Focus on strong 2-way interop with C, so your texel code runs with C code as smoothly as
Clojure runs with Java or Kotlin code.


## Description

We try to stay as close to C as possible to keep the language as minimal as possible while
bringing some features that can be cleanly translated to C.

It can be as interactive as smalltalk in the interpreter, and as fast as C when compiled.
(and somewhere in the middle with the JIT)

Choosing an interactive language that's easy and fast to iterate with shouldn't sacrifice
your codebase's performance. Just develop interactively and compile when you want to ship
fast binaries for production.

It's similar to ClojureNative or Nim, runs interpreted as well as transpiled to C.

Texel focuses a lot on 2-way C interop, meaning you can use any C library in your texel programs,
and you can export your texel code as C libraries you can use in C or any language with an FFI
(that means pretty much any language).

It's also a different take on the "Write once, runs everywhere" approach. A compiled texel program
doesn't need an interpreter or a bytecode VM, it is mostly portable C code, and platform-specific
declarations are easy with tags (like `@windows` or `@posix`), similarly to the #ifndef hack in C.


## Philosophy

**A modern syntax but no dark magic**, optional implicit typing for variables but no auto types conversion, 
basically tries to avoid what C/C++/Java/\[...] programmers fears in Javascript or Python.

**Transpiles to C** for maximal portability.
Should run on pretty much anything you find a C compiler for.

**Integrates with the best tools of the C ecosystem**:
- Clang/GCC/TinyCC/ZigCC and other C compilers -- i.e: use zig cc for easy cross-platform dev and tests, then
use Clang for official releases to get faster and more optimized binaries
- Emscripten -- export your programs to the web in webassembly
- ASAN/UBSAN -- Google's address and undefined behavior sanitizers
- Valgrind -- catch problems the compiler doesn't before they crash your PC

**Offer Python/JS/Clojure's development speed and comfort**:
- A powerful repl to explore the language or for clojure-style repl-driven dev and testing
- plugins for common IDEs (vim/neovim and VSCode today; emacs, Xcode... later)

**C dictates the standard behaviors**, except where we make a clear different choice. Texel transpiles to C anyway
so even design choices that differ from C should translate to C code cleanly.

**Like Zig**, we want to offer a modern alternative to C development, trying only to improve **ergonomics** and
**intuitivity** without sacrificing **C's freedom and raw power**.

**Like Nim and Go**, we believe intuitive and high-level languages shouldn't have to be interpreted and slow.

**Like clojure or smalltalk**, in interpreted mode, Texel is self-aware. You can **debug and experiment in
live from the repl**.


## Goals

- Easy to learn and fun to use
- Stay very close to C under the hood
- full 2-ways C interop
- Easy to export C modules for other languages
- High-level yet predictable (no js-style crazy auto type conversion).
- The syntax should be flexible enough so it's possible to make concise lua/ruby-like code just like
it should be possible to manage everything by hand like in C when desired
- Extensive macro system (homoiconicity)
- It should be easy to make portable/cross-platform
- It should be easier to write safe code than with C
- Garbage collector activated by default but manual memory management possible
- Provide simple and intuitive OOP
- Provide modern high-level syntax (like pipes, spread operators, "+%" zig-like wrapping operations...)


## TODO

- static site builder inspired by hugo
- Build documentation website from this codebase's texel docs (so it's possible to point a line of the
  compiler's code when talking about a feature)
- embed code examples in the docs and a wasm build of the interpreter to test texel on the website
- study if it's possible to make reliable module exporter tools that compile texel code into modules for other
  languages (the C library export already exists: `texelc build --lib`)
- study if it could be possible to import other language libraries and files by automatically embedding
  a runtime in the generated C code (lua, python, js, guile...) to make using a python library as easy
  as using a C or texel library
- make GC usage detection so we embed and run the GC ONLY when requirering it, so a fully memory-managed
  program don't get slowed by an unused GC.
- **doc generator**: a first version is in (`texelc doc`: markdown, html, man pages, text, json; design in docs/DOCGEN.md),
  inspired by the bests (Ocaml odoc, swift docc, nim docgen, rustdocs, JSdocs...). Still to do: print the docs of a library
  or a function from the REPL, and feed more IDE features like with typescript, rust, zig, etc.
- zig-like "no hidden allocation" and indicate functions that returns an allocation that can fail

### Plan (suspended work)

1. **Settle the syntax**: done (docs/SYNTAX_NEXT.md, built 2026-12-24). Optional braces and `;`, `if let`, match arms without
   `|` and with guards, `"""` strings and digit separators, `slice[T]`, `_` privacy, the short type names. No migration tool
   was needed: the old syntax is still valid. `##` doc comments are read by `texelc doc`.
2. **Write real programs in texel** and keep the friction log (docs/APPS.md): a jq-like JSON tool (`tq`), the Markdown
   static site generator (also the "static site builder" above), a tree/outliner editor. They find what the tests do not.
3. **Dev tools written in texel** (the ecosystem is the pitch): `texelc fmt`, `doc` and `test` exist, as does a safety workflow
   behind one flag (`--safe`, more to come). Still to do: a package manager.
4. **Friction already found** (docs/APPS.md): `Result` helpers (`is_ok`, `unwrap_or`, `map_err`) are in the prelude. Open: release the
   value of a `match` at the end of the match (an open file stays open until the end of the block); a `match` arm that can
   assign or `return`.
5. **Clean up the bootstrap**: done (2026-12-24). The Nim compiler and its tests are deleted (git tag `nim-last` keeps them), the test
   runners are texel programs (`std/testing`), and the compiler builds from the committed C seed. Still open: move the
   compiler to `std/fs` and drop the old file functions of `std/os`. The `expand`, `tokens` and `ast` commands are back.
6. **Platforms and CI**: a GitHub CI matrix exists (Linux, macOS, FreeBSD, Windows under wine, wasm; some jobs still
   experimental). Still to do: a native Windows run, Android and iOS when it matters; the full Windows suite only at milestones.
7. **Speed, later and measured** (docs/BENCHMARKS.md): `--opt` on by default after weeks of green runs, constant factors of
   `Map`, a bytecode interpreter (the tree walker is about 14x slower than Lua), a better JIT backend, and a C embedding
   API like Lua's.
8. **Language and library, when a program needs them**: `select` and timeouts for threads, time zones, generic interfaces,
   `weak[Interface]`, a real name and file extension for the language (`.tx` and `.txl` are taken).
9. **C++ interop** (after C is solid; details in docs/DESIGN.md): the output stays C. `import c "x.hpp"` would read the C++
   header with libclang in C++ mode and write `extern "C"` glue (a `.cpp` the C++ compiler builds, plus a C header), then use it
   like any C import: namespaces, overloads, default arguments, classes with constructors/destructors/methods, C++ exceptions
   turned into `Result`, `std::string` and `vector<T>` for the types you name. Cached, so the REPL pays the C++ compile once.
   Not planned: general templates (Eigen, Boost), subclassing C++ classes from texel at first. For C++ users of texel libraries:
   the C export already works (`extern "C"` guards); later a generated header-only C++ facade (RAII classes, namespaces).
   Proof of concept done by hand (a C++ class wrapped in glue, same output compiled and interpreted).
10. **Survey of C-like languages** (docs/SURVEY.md): what Zig, Odin, D, Go, Pony, Objective-C/Swift and others did, to give the
   syntax and feature set their final shape early; it ends with a checklist of what to decide before the parser is touched again.

### Syntax ideas

The main idea is to make a syntax that is as high-level as python or js while keeping C's underlying behavior
visible and predictable. A C dev should be able to write python-like code and be able to guess what C code
will be generated.

Another principle is that we should limit the use of special characters to what makes things much more readable
(such as arithmetics operator, bit operators, etc.), so writing texel code limits the finger gymnastics it imposes
to devs. When using special characters, we should favor the ones that are the most easily accessible on most
keyboard layouts. Some special characters are also appreciated where they can make code compact and clean (such
as the "|>" pipes or the "|" match arm, the "0..n" notation, etc.).

- **C-like var and function declaration**: considered and **decided against**: we keep `var x: T` and `fn f(a: T): R`, which read
cleaner even if they take a ":" more (docs/SURVEY.md has the comparison).
- **Optional curly-brackets and semicolons**: **done**. It makes hardcore C devs' lives easier as it not only allows
much more C-like syntax while keeping the more concise nim/python feeling for those who likes it, while also
allowing everyone in-line line breaks with semicolons (a bit like javascript's optional end-line semicolons,
also applied to nesting curly-brackets). Braces, `;` and indentation can be mixed in one function.


## Who it is for

- **Nim/Crystal users** and people that want the **native speed without the complexity** of a
low-level language like C or Rust.
- People that need **portable/cross-platform code** with few or no platform-specific code and without
running as slow as python
- People that are jealous of clojurists because they want a nerdy language they can use in a strong
ecosystem too, but don't like lisp that much


## Notable features

- minimalist core syntax (+ some cool modern features like Elixir's "|>" pipes)
- extensible macro system (like Lisp or Nim, "code is data")
- optional garbage collector
- transpile to C
- offers fast iteration and interactive repl but native speed when compiled


## Transpilation

Instead of compiling directly to assembly or to LLVM IR, we can transpile texel code
into C code. Targeting C not only gives us the maturity and the extensive optimizations
of C compilers like Clang or GCC, it also lets us support all the targets those C compilers
support (amd, arm, wasm and many more). On top of that, for a texel program using C code or
libraries, it makes the transpiled program more efficient than a program in another language
talking to C code through the FFI.

For now, we aim at only targeting C and supporting it very well rather than supporting
poorly many targets.


## Interpreter

To offer fast iteration, an interactive REPL and scripting abilities, it's also possible
to run texel in an interpreter.

Focus on small size and memory footprint instead of speed, the JIT is here for this.

The interpreter also focuses on "performance" but not as execution time of texel itself, but
rather by optimizing the texel code that interfaces with the C FFI so the texel code is slow
but calls functions from the C program it's embedded into near-instantly.

To keep the texel interpreter simple and straight-forward, there is **no C interpreter**.
Instead, **when C libraries and imports were compiled ahead of time**, they are simply
accessed like any language can talk through the C FFI, and when required and if TCC is
present, the **imported C code is compiled just-in-time by TinyCC**


## JIT

Priority on speed, aim at optimized LuaJIT performances. Tries to have a memory footprint
much closer to LuaJIT than NodeJS. Secondary focus on small binary size and cross-platform
support.

**For now** the "JIT" refers to a C compiler ran at execution time (TinyCC).
Its current use is mainly to be able to import C code and libraries in the REPL or when running
from the interpreter. Right now, when using the JIT, the texel code is transpiled to C before
being compiled with TinyCC and ran from memory.

**Later**, a full JIT (jitting also the texel code directly, not only C code) is planned, using
LuaJIT as our inspiration and reference for its incredible performances.
