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
| interpreter (done, `compiler/interp.nim`) | reuse `rt.h` semantics exactly; C interop via libffi (done, see below) |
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

## The interpreter, and keeping it the same as the C backend

`texel run --interp FILE` runs the typed IR directly (`compiler/interp.nim`, no C compiler involved);
`texel repl` is the interactive session on top of it; `--interp-macros` (implied by `--interp`, always on in the
REPL) runs macros in it too, so they cost no C compile. It follows the C runtime rule for rule: checked integer
arithmetic with the same messages, the same reference counts (a `drop` runs at the same moment, `weak` sees the
same death, the leak check counts the same objects), the same formatting (it calls the C library's `snprintf`),
the same hash. Structs and enums are copied when read from a place, pointers are a cell plus an offset.

Four rules keep the two backends from drifting apart:

1. **One IR, no `else`.** Both backends handle IR nodes with a `case` that has no `else` branch, so adding an
   `ExprKind`, `StmtKind` or `Builtin` to `ir.nim` stops both from compiling until each says what it means.
   `tests/layering.sh` also keeps `interp.nim` from importing anything but `ir` (and `diag`).
2. **One corpus, every backend.** `tests/programs.nim` runs every test program in each configuration, the
   interpreter included, against the same `# expect:` lines. A feature is not done until it passes both.
3. **Differential check.** `texel same FILE` runs a program compiled and interpreted and reports the first
   difference in stdout, exit status or abort message. `tests/fuzz_arith.py N SEED` generates random programs of
   integer/float operations and runs each through `texel same` (8 of them are part of `tests/run.sh`; run more,
   with other seeds, when touching arithmetic). I checked that it notices a deliberately broken `*%`.
4. **The C runtime is the specification.** Behaviour is decided in `runtime/rt.h` and `docs/DESIGN.md`; when the
   two disagree the interpreter is changed, not the other way round.

C calls in the interpreter (`compiler/ffi.nim` binds libffi and `dlopen`; `interp.nim` does the marshalling):
- `-l NAME` / `-L DIR` load libraries (`libNAME.so`, also versioned names) and the process's own symbols (libc, libm) are
  always visible. A function with no symbol (a macro, or `static inline` in a header) says so: only the compiled
  program, which includes the header, can use it.
- Interpreter memory is typed cells, not bytes. A pointer to it is **copied into a C buffer for the length of one call and
  copied back afterwards** (so `qsort` sorts the array, an out-parameter such as `&db` receives C's pointer). The element type
  comes from the pointer's type (`Ty.origin` remembers it through a conversion to `void*`). Consequences: a pointer
  to a plain variable or field lends only that one value; C must not keep such a pointer after the call returns.
- Pointers that come from C stay raw addresses: they can be passed back, compared with `NULL`, and read or written one element
  at a time (`p[i]`, `*p`, `p[i].field = v`), so a struct in C memory can be changed field by field.
- `fnptr` / lambdas passed to C become libffi closures that call into the interpreter (a texel abort inside one unwinds through
  C's frames, which works but is not clean C).
- `c"..."` and `s.c_str()` are NUL-terminated copies kept for the whole run. C variables (`stdout`) are read from their symbol.
- Struct arguments and results, variadic calls (`printf`) and 8..64-bit integers, floats, bools and plain enums are handled.
- **`alloc` is real C memory** (`calloc`, zeroed), so a block can be cast to another pointer type (`bytes as uint32_t*`), handed
  to C, kept by C, and used by `Arena`. The interpreter keeps a table of its blocks with a 16-byte guard after each, and checks
  every access to one: **use after free**, **out of bounds** and **double free** abort with the same exit status 101 the
  compiled program gets from the sanitizers (the C build leaves these to ASan/valgrind). `TX_LEAKCHECK` also counts
  blocks that were never freed. Tests for the checks are `interp-only` (`tests/programs/abort_raw_*.texel`).
- Still unsupported: casting a pointer into *interpreter* memory (a local, a field, an array element) to another type.

Other differences: it allows 5000 nested calls and then reports "stack overflow" (compiled code simply crashes
at some larger depth), and the leak check counts objects, arrays and closures but not strings (compiled code counts strings too).

## The REPL

Each input is parsed; declarations (`fn`, `struct`, `class`, `enum`, `interface`, `const`, `macro`, `import`)
are remembered, and everything else becomes the body of a function `repl_input` that is checked together with
all remembered declarations and run in a frame that lives for the whole session. Top-level `let`/`var` stay
alive (the checker is told which names earlier inputs left, and does not release them at the end of the input).
A final expression is printed. An input that fails to check or aborts leaves the session as it was. Blocks end
with an empty line; `:vars`, `:reset`, `:help`, `:quit`. Positions in error messages refer to the session's
combined source, so only the line excerpt is shown. A redefined variable's old value is not released (a small leak
for the length of the session).

## The third way to run: TinyCC (`compiler/tccjit.nim`)

`texel run --jit` takes the C that `emit-c` makes and compiles it in memory with TinyCC, loaded at run time with `dlopen`
(`TEXEL_LIBTCC`, `libtcc.so` next to the binary, or the system). It is optional and never linked, because TinyCC is LGPL. It needs
no changes in the front end or the C backend: it is a different consumer of the same C, like `cc`. `tests/programs.nim` adds a
`tcc jit` configuration whenever `texel jit-available` succeeds, so every test program must give the same result compiled by gcc and
clang, interpreted and jitted. TinyCC does not optimise and has no sanitizers; release builds and `--sanitize` stay on gcc/clang.
A second use in the same file: an imported C source (`import c "x.c"`) is compiled in memory by `loadCSources` for the interpreter
and the REPL, and `ffi.extraSymbols` makes `findSymbol` look in those units first, so the existing libffi call path serves it.
Macros run in the interpreter under `--jit`, so a jitted run needs no C compiler at all. Not done: the REPL and macro drivers
through TinyCC, `tcc_add_symbol` for host callbacks, and in-process live replacement of functions.

## Debugging hooks in the interpreter

`exec` calls `dbgStep` before every statement when a `Debugger` is attached (`Session.dbg`); `panic` calls `dbgAbort` first. They
decide to stop (breakpoint, `step`/`next`/`finish`, function entry, abort) and call `Debugger.onStop`, which is the prompt in
`compiler/dbg.nim`. Frames record their function, line and typed variable names (`Frame.names` carries each variable's type), which
is all `bt`, `locals` and the value formatter (`fmtVal`) need. `print EXPR` is the REPL machinery run inside a stopped frame:
`repl.nim` re-checks the program's declarations plus `let _dbg_value = EXPR` with the frame's variables seeded as REPL variables,
and `runReplIn` runs it in that frame without replacing the session. Because `exec` is the only hook, a backend added later
gets stepping by calling the same two functions; the C build uses gdb instead (`runtime/texel-gdb.py`).

