# texel-lang

A very high-level language that can be both interpreted or transpiled to C.

It's mostly a language that tries to be as simple and high-level as possible without
hiding too much of what's going on.

We try to stay much closer to C than C++ in terms of complexity and features, so we keep the
language as minimal as possible while bringing some features we'd expect any modern language
to have (such as object-oriented programming).

## Notable features

- minimalist core syntax (+ some cool modern features like Elixir's "|>" pipes)
- extensible macro system (like Lisp or Nim, "code is data")
- optional garbage collector
- transpile to C
- 

## Transpilation

Instead of compiling directly to assembly or to LLVM IR, we can transpile texel code
into C code. Targetting C not only gives us the maturity and the extensive optimizations
of C compilers like Clang or GCC, it also makes us support all the targets those C compilers
supports (amd, arm, wasm and many more). On top of that, for a texel program using C code or
libraries, it makes the transpiled program more efficient than a program in another language
talking to C code through the FFI.

For now, we aim at only targetting C and supporting it very well rather than supporting
poorly many targets.
