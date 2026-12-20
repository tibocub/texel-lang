# texel-lang

A very high-level language that can be both interpreted or transpiled to C.

It's mostly a language that tries to be as simple and high-level as possible without
hiding too much of what's going on.

We try to stay much closer to C than C++ in terms of complexity and features, so we keep the
language as minimal as possible while bringing some features we'd expect any modern language
to have (such as object-oriented programming).

## TLDR

It's similar to Nim, but even simpler and runs interpreted as well as transpiled to C.

Texel focus a lot on C (2-way) interop, meaning you can use any C library in your texel programs
and you can export your texel code as C libraries you can use in C or any language with an FFI
(pretty much any programming language).


## Goals and philosophy

- Easy to learn and fun to use
- Stay very close to C under the hood
- full 2-ways C interop
- Easy to export C modules for other languages
- The syntax should be flexible enough so it's possible to make concise lua/ruby-like code just like
it should be possible to manage everything by hand like in C when desired
- Extensive macro system (homoiconicity)
- It should be easy to make portable/cross-platform
- It should be easier to write safe code than with C
- Garbage collector activated by default but manual memory management possible
- Provide simple and intuitive OOP
- Provide modern high-level syntax (like pipes, spread operators, "+%" zig-like wrapping operations...)


## Who it is for

> Just **conceptually**, right now texel is **far from ready for production**.

- **Nim/Crystal users**, and people that want the **native speed without the complexity** of a low-level language like C or Rust.
- People that needs **portable/cross-platform code**
- 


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
