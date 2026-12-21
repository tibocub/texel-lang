# texel-lang

> Let's normalize making high-level languages fast.

A high-level language that can be both interpreted and transpiled to C.

Focus on strong 2-way interop with C, so your texel code runs with C code as smoothly as
Clojure runs with Java or Kotlin code.


## Description

We try to stay as close to C as possible to keep the language as minimal as possible while
bringing some features that can be cleanly translated to C.

It can be as interractive as smalltalk in the interpretter, and as fast as C when compiled.
(and somewhere in the middle with the JIT)

Chosing an interractive language that's easy and fast to iterate with shouldn't sacrifice
your codebase's performance. Just develop interactively and compile when you want to ship
fast binaries for production.

It's similar to ClojureNative or Nim, runs interpreted as well as transpiled to C.

Texel focuses a lot on 2-way C interop, meaning you can use any C library in your texel programs,
and you can export your texel code as C libraries you can use in C or any language with an FFI
(that means pretty much any language).

It's also a different take on the "Write once, runs everywhere" approach. I doesn't rely on an
interpreter or a bytecode VM, it mostly focus on translating to portable C code and allowing
easy platform-specific declarations with tags (like @Linux), similarily to the #ifndef hack in C.


## TODO

- docs system inspired by nimdocs and jsdocs
- static site builder inspired by hugo
- Build documentation website from this codebase's texel docs (so it's possible to point a line of the compiler's code when talking about a feature)
- embed code examples in the docs and a wasm build of the interpreter to test texel on the website


## Goals and philosophy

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


## Who it is for

- **Nim/Crystal users** and people that want the **native speed without the complexity** of a
low-level language like C or Rust.
- People that needs **portable/cross-platform code** with few or no platform-specific code and without
running as slow as python
- People that are jealous of clojurists because they want a nerdy language they can use in a strong
ecosystem too, but don't like lisp that much


## Notable features

- minimalist core syntax (+ some cool modern features like Elixir's "|>" pipes)
- extensible macro system (like Lisp or Nim, "code is data")
- optional garbage collector
- transpile to C
- offers fast iteration and interractive repl but native speed when compiled


## Transpilation

Instead of compiling directly to assembly or to LLVM IR, we can transpile texel code
into C code. Targetting C not only gives us the maturity and the extensive optimizations
of C compilers like Clang or GCC, it also makes us support all the targets those C compilers
supports (amd, arm, wasm and many more). On top of that, for a texel program using C code or
libraries, it makes the transpiled program more efficient than a program in another language
talking to C code through the FFI.

For now, we aim at only targetting C and supporting it very well rather than supporting
poorly many targets.


## Interpreter

To offer fast iteration, an interactive REPL and scripting abilities, it's also possible
to run texel in an interpreter. 

To keep the texel interpreter simple and straight-forward, there is **no C interpreter or JIT**.
Instead, **C libraries and imports are compiled ahead of time** if necessary, but unless it's
the first run, the libraries and functions are likely already compiled.
