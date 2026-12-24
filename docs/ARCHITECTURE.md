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

## How the parser reads lines and blocks (`selfhost/parser.texel`)

The lexer makes no indent tokens. Each token carries `first_on_line`, `col` and `indent` (the column of its line's first token); the parser keeps `indent` (the column
of the statements of the block it is in), `nest` (above 0 inside `(`, `[` or `{` expressions: newlines mean nothing) and `deep` (is it reading a value?).

- `parse_block_of(mode)` reads an indented block, or `parse_braced(mode)` when the next token is `{`. Both end a statement at a newline or a `;`; a `}` also ends one. In
  braces each statement's own column is the reference for "deeper", so odd indentation in C-style code is fine. `else_follows` accepts an `else` on its own line under the
  `if` or right after the `}`.
- `continues(t)`: does a token at the start of a line go on with the statement? Yes after an open bracket or a trailing operator, for an operator that cannot start a statement,
  and, when `deep` is set (the right side of `let`, `=`, `return`), for any deeper line that starts `+ - * & ?`. `parse_if`, `parse_match` clear `deep` while reading their header, because
  the next deeper line is the body.
- `parse_match`/`parse_arm`: arms are lines at the arm column, or `;`-separated in braces; a leading `|` is skipped; `a, b => ...` becomes one `Arm` per pattern with a copy of
  the body (`clone_node` in `ast.texel`); `if cond` fills the arm's guard slot; patterns go through `parse_pattern`, where a bare `|` is an error.
- `if let p = e` is desugared here, in the parser, to a `match` (a `_` arm holds the `else`), so the checker never sees it.
- The checker lowers a `match` with guards in two phases (`match_select`, then the usual chain on the arm number held in a temporary): see `match_expr` in `check.texel`.
- Names and field privacy are one pass over the merged tree (`modules.texel`, `walk_names`): the same rule for a `_name` and a `_field`.

## The Nim compiler is frozen, and will be deleted (2026-12-22)

`compiler/` (Nim) is the old bootstrap stage and the reference the `*_same` tests compare against. **Nobody edits it any more, not even for bug
fixes**: a fix goes into `selfhost/` alone. The plan is to delete it, step by step, once nothing of ours is written in Nim: the compiler,
but also the test runners `tests/programs.nim`, `tests/roundtrip.nim` and `tests/syntax_cases.nim`. Until then the `*_same` tests keep running
while they pass; when an intentional change in `selfhost/` makes a program differ from the Nim compiler's output, move that program to
`tests/texelc/` (texelc only) instead of changing Nim. (Older text: a new language feature is
built in `selfhost/` (the compiler written in texel) alone, with its tests in `tests/texelc/`: `tests/run.sh` runs those programs only in the
configurations driven by `texelc` (compiled, interpreter, JIT), and the comparison scripts never see them because they read `tests/programs/`.
Rules that follow: `selfhost/` and `std/` must not use a feature the Nim compiler lacks (stage 1 has to parse and compile them) until the seed is
regenerated and the Nim stage is retired; the runtime (`runtime/rt.h`) and the standard library are shared and may change freely.

Known, left alone because the Nim stage only bootstraps: its source-position lookup (`lineCol`) rescans the file for every node, so it type-checks the
compiler's own source in 9.3 s where `texelc` takes 0.9 s since `SourceMap` keeps each file's line starts (found with `texelc prof`, see `BENCHMARKS.md`).

## IR rules

The typed IR is what every backend and the optimizer read, so its rules are what is expensive to change later. `texelc ... --verify` checks
the ones below on the IR the checker made (and again after `--opt`); `tests/verify.sh` runs it over every test program.

Rules that hold (`selfhost/verify.texel` enforces them):
1. Every expression has a type (except the empty one). A variable declaration has a type.
2. Every variable an expression names is a parameter, a variable declared in the function, or a global.
3. Reference counting is explicit: a `retain` takes a counted value; a `release` statement releases a counted value. Nothing is counted behind
   the backends' back, which is why `@nogc`, the optimizer and a future bytecode VM can all work on the IR alone.
4. A call to a known function passes as many arguments as it has parameters.
5. A counted temporary declared with a value (`var tx_t1 = retain(...)`) is never assigned again.
6. A variable is not read after its `release` in the same block (or a block inside it), unless it is assigned or declared again first. Code after a
   `return`, `break` or `continue` is never reached and is not checked. This rule found a checker bug that no test had: a `match` arm ending in a
   call that returns nothing ran the call after the arm's releases (`b.add(wrap(s))` read a freed string). It was in `std/prelude` too (`Task.poll`,
   `Gen.advance`), where it went unnoticed because the freed payload was still kept alive by the enum.

Things that look like rules but are not (a pass must handle them; each one was found the hard way):
- A temporary's name can be declared **more than once** in a function: a `defer` body is emitted at every exit.
- A `?:` or `??` result temporary is declared **empty** and assigned in each branch (`var tx_t2: str` ... `tx_t2 = ...`).
- A `return`, `break` or `continue` repeats the releases of the scopes it leaves, inside its own branch. So a temporary has **more than one
  `release`** and removing its retain means removing every release of that name.
- A temporary's release is usually in the block that declared it, but not always the next statement; other code runs in between.
- Passing a counted value is borrowing, with the caller holding it unless it is a plain local (`DESIGN.md`, "When the caller holds an argument").
- `return expr` evaluates `expr` before deferred code runs.

## The IR optimizer (`selfhost/opt.texel`, opt-in)

Between the checker and a backend `texelc --opt` runs one pass over the IR, so the compiled code, the JIT and the interpreter see the same
smaller program. It is not part of the comparison with the Nim compiler: `check_same`, `backend_same` and the seed read the IR before it, and
`texelc ir` prints the unoptimized IR unless you add `--opt`. What it does and why it is off by default: `BENCHMARKS.md`.

## Keeping backends honest

Different backends only stay equivalent if someone compares them (wax and Haxe diverged because
nobody did). `tests/programs/*.texel` is that comparison: each program states its expected output,
exit status and abort message in its leading comments, and the same file runs on every backend and
C compiler configuration (gcc with UBSan/ASan, gcc portable, clang). A new backend is done when it
passes all of them. Today there is one backend, so the matrix is C compilers.

## What each backend would face

| backend                               | the hard part                                                                                                                                        |
|---------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------|
| C (done)                              | none: the IR was shaped for it; the runtime is `runtime/rt.h`                                                                                        |
| C++                                   | mostly the C emitter with `<cstdint>` spellings; interop with C++ headers is a separate, larger topic                                                |
| interpreter (done, `compiler/vm.nim`) | reuse `rt.h` semantics exactly; C interop via libffi (done, see below)                                                                               |
| JavaScript                            | 64-bit integers (BigInt or pairs), and `uint32_t` wraparound; the IR states exact widths so a backend can choose, but speed on `int64_t` will suffer |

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

`texel run --interp FILE` runs the typed IR directly (`compiler/vm.nim`, no C compiler involved);
`texel repl` is the interactive session on top of it; `--interp-macros` (implied by `--interp`, always on in the
REPL) runs macros in it too, so they cost no C compile. It follows the C runtime rule for rule: checked integer
arithmetic with the same messages, the same reference counts (a `drop` runs at the same moment, `weak` sees the
same death, the leak check counts the same objects), the same formatting (it calls the C library's `snprintf`),
the same hash. **Its memory is C's memory** (see below): the sizes and offsets of every type come from `compiler/layout.nim`.

Four rules keep the two backends from drifting apart:

1. **One IR, no `else`.** Both backends handle IR nodes with a `case` that has no `else` branch, so adding an
   `ExprKind`, `StmtKind` or `Builtin` to `ir.nim` stops both from compiling until each says what it means.
   `tests/layering.sh` also keeps `vm.nim` from importing anything but `ir`, `layout`, `diag` and `ffi`.
2. **One corpus, every backend.** `tests/programs.nim` runs every test program in each configuration, the
   interpreter included, against the same `# expect:` lines. A feature is not done until it passes both.
3. **Differential check.** `texel same FILE` runs a program compiled and interpreted and reports the first
   difference in stdout, exit status or abort message. `tests/fuzz_arith.py N SEED` generates random programs of
   integer/float operations and runs each through `texel same` (8 of them are part of `tests/run.sh`; run more,
   with other seeds, when touching arithmetic). I checked that it notices a deliberately broken `*%`.
4. **The C runtime is the specification.** Behaviour is decided in `runtime/rt.h` and `docs/DESIGN.md`; when the
   two disagree the interpreter is changed, not the other way round.

### Memory layout

Every value in the interpreter lives in real memory laid out as the C backend's structs are, so there is nothing to convert:
- `compiler/layout.nim` computes the size, alignment and field offsets of every texel type with C's rules (a `str` is 24 bytes,
  a class is a 24-byte `tx_obj` header (count, weak count and flags, drop function, place in the cycle collector's list) then its fields with the base class first, an array is `{ hdr; len; cap; data }`, a
  data enum is `{ int32_t tag; union }`, a closure environment is `{ tx_clo; captures }`).
- **The C compiler checks those numbers.** `texel layout-check FILE` prints the generated C plus a `_Static_assert` for every
  size and offset; `tests/layout.sh` compiles that for the whole corpus, so a type that the interpreter lays out differently
  from the compiled program fails to build.
- Locals, arguments and temporaries are on one big interpreter stack (512 MB of untouched zero pages). Objects, arrays,
  closures and strings are `calloc`ed counted objects, retained and released exactly as `rt.h` does (the object header
  holds a real C function pointer, a libffi closure per class, so code outside the interpreter can call it).
- C calls (`compiler/ffi.nim` binds libffi and `dlopen`; `vm.nim` builds the call): `-l NAME` / `-L DIR` load libraries, and
  the process's own symbols (libc, libm) are always visible. A function with no symbol (a macro, or `static inline`) says
  so: only the compiled program, which includes the header, can use it. Arguments are passed as they are: **a pointer to
  a local, a struct, an array element or an object field is a real address**, so `qsort` sorts a texel array in place, C can
  keep a pointer, and a pointer can be cast to any other type (`tests/programs/memory_layout.texel`).
- `fnptr` / lambdas passed to C become libffi closures that call into the interpreter (a texel abort inside one unwinds
  through C's frames, which works but is not clean C). A `fnptr` value is that code address.
- `c"..."` and `s.c_str()` are NUL-terminated. C variables (`stdout`) are read from their symbol.
- Struct arguments and results, variadic calls (`printf`) and 8..64-bit integers, floats, bools and plain enums are handled.
- **`alloc` is real C memory** (`calloc`, zeroed). The interpreter keeps a table of its blocks with a 16-byte guard after
  each, and checks every access through a pointer into one: **use after free**, **out of bounds** and **double free** abort
  with the same exit status 101 the compiled program gets from the sanitizers (the C build leaves these to ASan/valgrind).
  `TX_LEAKCHECK` also counts blocks that were never freed. Tests for the checks are `interp-only`
  (`tests/programs/abort_raw_*.texel`). Memory that is not from `alloc` (stack, objects, C's) is not bounds-checked.
- The REPL keeps its variables at the bottom of the stack between inputs; the debugger evaluates expressions in a paused
  frame's own memory, so `print n = 7` writes the running program's variable.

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


## The compiler in texel (`selfhost/`)

`selfhost/` holds the front end, checker, C backend and driver written in texel (`texelc`); `docs/SELFHOST.md` has the plan and what is left.
Each stage is kept equal to its Nim counterpart by a comparison test, so the two cannot drift apart unnoticed:

| Stage | Test | Compares |
|---|---|---|
| lexer, parser, printer | `lexer_same.sh`, `parser_same.sh`, `printer_same.sh` | tokens, trees (kinds, spans, flags), printed text |
| modules, prelude | `modules_same.sh` | the merged tree |
| checker | `check_same.sh` | the typed IR dump |
| C backend | `backend_same.sh` | the generated C, byte for byte |
| layout | `layout.sh` | the `_Static_assert`s of `layout-check` compile against `rt.h` (the Nim layout is no longer the reference: the header grew to 24 bytes, 2026-12-23) |
| interpreter, jit | `programs.nim`, configs "texel interpreter (texelc)" and "tcc jit (texelc)" | every test program's output and exit status under `texelc run --interp` |
| debugger | `debug_same.sh` | the output of 8 command scripts fed to `texel dbg`/`repl` and `texelc dbg`/`repl` |
| REPL | `repl_same.sh` | the output of six sessions (`tests/repl/*.txt`) fed to `texel repl` and `texelc repl` |
| macros | `macros_same.sh` | output and exit status of every macro program |
| `--lib` | `export.sh` | the header, and that Python and a C program can call the library |
| the seed | `seed.sh` | `bootstrap/texelc.c` builds with a plain C compiler, and the compiler it makes reaches the same fixpoint as the current sources |
| whole compiler | `bootstrap.sh` | stage 1 and stage 2 emit identical C, equal to the Nim compiler's |
| features only texelc has (`gen fn`, `async`, the new syntax: braces, `;`, guards, `if let`, `"""`) | `tests/texelc/*.texel` through `programs.nim` | there is no Nim counterpart to compare with, so each program must give the same output compiled (sanitizers, leak check), interpreted and jitted |

`selfhost/coro.texel` is such a feature's lowering pass: it turns a checked `gen fn` body into a frame class and a `resume`
function over the ordinary IR (see "Built so far" under Concurrency in `docs/DESIGN.md`), so the backends, the interpreter, the
JIT and the debugger did not change.

When you change the language in the Nim compiler, change the texel one in the same commit and run these; `tests/run.sh` does.
