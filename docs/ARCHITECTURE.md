# Architecture

```
source ─ lexer ─ parser ─▶ AST ─ check (types + lowering) ─▶ core IR ─┬─▶ backend_c ─▶ C ─▶ cc
        compiler/            ast.nim        check.nim          ir.nim  ├─▶ interpreter   (planned)
                                                                       └─▶ C++, JS, ...  (possible)
```

## The rule

`compiler/ir.nim` is the **core**: a small typed, fully lowered language (statements and pure
expressions; no expression-valued `if`, no blocks as values) whose semantics are written at the top
of that file once: integer widths, overflow aborts, wrapping operators, shifts, casts, conditions,
the abort format and exit status 101.

- The front end (`lexer`, `parser`, `ast`, `check`) produces IR and knows nothing about backends.
- A backend imports `ir` (and `diag`) and nothing else. It must not import `ast`, `parser`,
  `check` or another backend. `tests/layering.sh` enforces this.
- Anything platform-dependent is a `Target` field or lives in the `c` namespace; the IR never
  guesses (`size_t` is `Target.ptrBits` wide).

So adding a backend means writing one module `emit(prog: IProgram): X` (source text, bytecode, or
an interpreter loop), plus its runtime for the builtins (`bWriteStr`, ... about six today).

## Keeping backends honest

Different backends only stay equivalent if someone compares them (wax and Haxe diverged because
nobody did). `tests/programs/*.texel` is that comparison: each program states its expected output,
exit status and abort message in its leading comments, and the same file runs on every backend and
C compiler configuration (gcc with UBSan/ASan, gcc portable, clang). A new backend is done when it
passes all of them. Today there is one backend, so the matrix is C compilers.

## What each backend would face

| backend | the hard part |
|---|---|
| C (done) | none: the IR was shaped for it; the runtime is `runtime/rt.h` |
| C++ | mostly the C emitter with `<cstdint>` spellings; interop with C++ headers is a separate, larger topic |
| interpreter | reuse `rt.h` semantics exactly; C interop via libffi (see DESIGN.md) |
| JavaScript | 64-bit integers (BigInt or pairs), and `uint32_t` wraparound; the IR states exact widths so a backend can choose, but speed on `int64_t` will suffer |

## C headers

`compiler/cimport.nim` (front end) reads declarations through libclang and hands the checker plain
IR types, so backends never see libclang: they only get `ieCCall`, `ieCVar` and the list of
`#include`s. A non-C backend would need its own way to call C (the interpreter: libffi, as
planned in DESIGN.md).

## Names in generated C

User functions become `u_<name>`; locals keep their name unless C would misread it; compiler
temporaries and runtime symbols start with `tx_`, a prefix texel code may not use.

`compiler/modules.nim` sits in front of the checker: it finds, parses and merges every imported file (and the embedded `std/`) into one tree, using the global offsets of `SourceMap` in `diag.nim`. Backends never see it.
