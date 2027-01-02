# Architecture

```
source ─ lexer ─ parser ─▶ AST ─ check (types + lowering) ─▶ core IR ─┬─▶ backend_c ─▶ C ─▶ cc
        selfhost/            ast.texel      check.texel        ir.texel ├─▶ interpreter  (vm.texel)
                                                                       └─▶ C++, JS, ...  (possible)
```

## The rule

`selfhost/ir.texel` is the **core**: a small typed, fully lowered language (statements and pure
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
- The warnings (`selfhost/lint.texel`) read the syntax tree, not the IR; the checker collects what only it knows and calls `collect_warnings`.
- The checker lowers a `match` with guards in two phases (`match_select`, then the usual chain on the arm number held in a temporary): see `match_expr` in `check.texel`.
- Names and field privacy are one pass over the merged tree (`modules.texel`, `walk_names`): the same rule for a `_name` and a `_field`.

## The runtime in one file or as its own object

`runtime/rt.h` is written once and has three forms, chosen by what the including file defines first (the comment at its top says the same):

| defined       | what the file is                                                                                                               |
|---------------|--------------------------------------------------------------------------------------------------------------------------------|
| nothing       | the default: the generated C and the whole runtime in one file, everything `static`                                            |
| `TX_RT_SPLIT` | a unit of a program built in pieces: types, macros, `static inline` functions and *declarations*; no state, no function bodies |
| `TX_RT_IMPL`  | the runtime's own unit (`#define TX_RT_IMPL 1`, `#include "rt.h"`): the state and the functions that are not `static inline`   |

Inside rt.h a function that is not `static inline` is a `TX_RT_API` declaration followed by its body under `#if TX_RT_BODIES`, and a variable is
`TX_RT_VAR(decl)` or `TX_RT_VARI(decl, init)`. Hot helpers stay `static inline` in every unit; only state and slow paths are shared, so there is one cycle
collector, one leak counter and one string-buffer stack however many units a program has (a program split without this had a copy of each per unit, and the
collector crashed on objects another unit had registered).

`texelc build --split-rt` writes the program as one C file for `TX_RT_SPLIT` and links it with the runtime object, which is built once per set of
flags (compiler, `-O`, sanitizers, `-D`s, the features the program uses: tasks, net, threads, console) and kept in `$TEXEL_CACHE`, else `~/.cache/texel`, as
`rt-<hash>.o`; the hash covers rt.h's text, so a new runtime never meets an old object. Speed: no difference measured on 7 benchmarks at `-O2` (fib, sort,
hashmap, strings, binary_trees, lexer, dispatch). `tests/programs.texel` runs every test program in this form too (`--only=split`).

## A program built in pieces (`--units`)

`texelc build --units` (also `run`, and `emit-c --units -o DIR`) writes the program as C files, one per module, and compiles each file to an object only when
it changed. It is what makes a rebuild of a large program take seconds: the compiler built from its own sources at `-O1` takes 94 s as one file; as 65 pieces it
takes 70 to 90 s cold (4 cores, noisy), 4.5 s when nothing changed (the front end), 4.7 s after adding a function with a lambda, 6.7 s after adding a class, 9 s
after editing a function of its largest module, 13 s after adding a field to a type one module uses and 60 s after adding one to `Ty`, which half the compiler
uses. `--time` prints how many units were compiled. The pieces of `build -o app` are kept in `app.units/`.

| file                                        | holds                                                                                                                                                                                   |
|---------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| one per module (`check.c`, `std_prelude.c`) | the function bodies of that module; a module whose C is longer than `--unit-lines` (6000) is cut into `check_0.c`, `check_1.c`, ... and a function goes to the one its name's hash says |
| `program.c`                                 | the class drop functions (their address says what class an object is of, so each exists once), the top-level variables, `main`, and `__init_globals`                                    |
| `program.h`                                 | only what every unit starts with (the feature defines, the imported C headers, `#include "rt.h"`), kept for reading and for the C compiler's dependency list                            |
| `rt.h` and the runtime object               | as with `--split-rt`: one runtime for every piece                                                                                                                                       |

**There is no shared header of types.** Everything a unit needs besides its own functions is a *snippet*: a function's prototype, a struct and its forward
`typedef`, a `retain`/`release`/`drop` helper, an array's struct and its helpers, an `own`/`is` helper, a function-pointer typedef, a virtual-call dispatcher,
a closure's environment. The backend builds the one-file program's header section by section, cuts each section into its declarations and definitions
(`split_items`, `item_names`: what a piece defines is read from its first line) and keeps them with the section they belong to and the order they were made in.
A unit is `header + the snippets it uses + its own functions`: the snippets are found by reading the text for names (`snips_used`), and those they use in turn,
and written in the order of the one-file program, so the order that compiles there compiles here. Two rules keep the closure small: a struct's body needs the
body of a type it holds by value but only the *name* of one it points to (`s_B *next`), and a function-pointer typedef needs names only. A piece that is
missing makes the C compiler fail, never a wrong program, because a unit is compiled from nothing but its own text.

So a unit changes when its own text does or when a type it uses does: a new function, class or lambda changes the unit of its module and `program`; a new
field changes the units that mention that type (a core type is a widely used C header all the same). A generic instance is written where its generic is
defined, so two programs that instantiate a module's generics differently have different units for it; a program that turns on a feature
(`TX_THREADS`, `TX_TASKS`, `TX_NET`) differs from one that does not in the first lines of every unit and shares nothing with it.

**The object cache.** A compiled unit is kept as `<cache>/obj/<unit>-<key>.o`, where the key is a 128-bit hash of the unit's text (which holds every type it uses), the text of the
headers it includes (found with `cc -MM`, by file name, not folder), the flags without their `-I` and the C compiler's name and version line. Nothing in the key
names the folder, so a fresh checkout, a copy of the tree, another project that holds the same unit, or the next stage of a bootstrap finds the object and
compiles nothing: the compiler built twice from two copies of its sources compiles 65 units the first time and none the second (70 s, then 4 s). `<cache>` is
`$TEXEL_CACHE`, else `$XDG_CACHE_HOME/texel`, else `~/.cache/texel` (the runtime object lives in the same place). An object is written under a temporary name and
moved, so two builds at once never see half of one. A build touches the objects it uses, and keeps the newest `TEXEL_CACHE_FILES` (default 4000) after it
links. The link is redone when the list of objects, the runtime object or the link flags changed. The jobs run `TEXEL_JOBS` at a time (default: the number of
cores) through `xargs -P`, the biggest unit first so the last one does not start late.

In practice: `make self` rebuilds `build/texelc` from the sources in pieces (a one-function edit compiles one unit, about 9 s, plus 4 s of front end). The test
suite builds the compiler, the leak-check compiler and the golden dump tools this way, so on a warm cache the quick suite takes about 3.5 minutes instead of 6 to
8. A cold build is bounded by the machine: on a 2-core laptop the pieces compile 1.3 times faster than one file, not 4 times.

**Where the quick suite's time goes** (`tests/run.sh` prints, for every step, the seconds on the clock and the seconds of processor time; the clock figure grows when steps share the
cores and when another program is running, so compare the processor figure). On a 4-thread i5-3320M with a warm cache (December 2026): the program matrix 155 s of processor time, `units`
97 (now 15), `layout` 80, `golden` 69, `doctest` 68, `bootstrap` 41, `threads` 32, `verify` 31, `txpm` 30; all steps together about 690 s of processor time, 224 s on the clock; cold, 620 to 650 s
on the clock. Changes that paid: `yaml` starts Ruby and Python once per phase, not once per document (56 s to 5 s, same results); `units` builds the compiler as `run.sh` does and
with the caller's cache, so the objects are found (97 to 15 s). One that did not: compiling the doc examples in pieces (`doctest`), expecting the std modules' objects to be shared between
examples, took 58 s instead of 41, because each example changes the module it is in and with it most of the pieces. What is left is mostly C compilation of generated programs under
nine configurations, which the cache cannot share (each configuration is a different set of flags).

Editing a function without changing the number of lines rebuilds one unit. Adding or removing a line shifts every `#line` and every `"file.texel:LINE"` location
below it, so it rebuilds the units of that module (the same as a C file). The names that make this hold are described in "Names in the generated C are stable".

A program that imports a C source file (`import c "x.c"`) is built as one file even with `--units`: the file is `#include`d into the C, so each unit would hold its
own copy of its functions, and of its `static` ones, which only that copy can call. The driver says so on stderr.

`tests/units.sh` holds all this (the unit counts above, and that the compiler built in pieces writes the same C for itself as the one-file compiler), and
`tests/programs.texel` runs every test program built in pieces, cut every 40 lines to exercise the cutting.

## Names in the generated C are stable

Editing one function may change the C of that function and of nothing else; this is what a split build needs (`txpm/design/incremental.md`), so no generated
name may come from a counter that other code also advances. The rules (`selfhost/check.texel` `lam_name`, `selfhost/backend_c.texel`):

- **Lambdas:** `tx_lam_<function>_<k>`, `k` counting the lambdas of that function in the order they are written (the function's key goes through `ident_of`, which is
  one to one, so `max[int]` and `max_int` cannot meet). A closure's `tx_env_`, `tx_mk_env_` and `tx_drop_env_` carry the same suffix. In the REPL, and for a lambda
  outside any function, the name is `tx_lam_0_<n>` from one running counter (every REPL input is `repl_input`, and earlier inputs' lambdas stay in later programs).
- **Function-pointer typedefs:** `tx_fn_<hash>`, an xxh3 hash of how texel spells the type, the same wherever the type is first met.
- **Class numbers** (`tx_new_cls`, the `switch` of interface calls): a hash of the class name, the next free number if two names collide, so adding a class renumbers no other.

`tests/stable_names.sh` holds this: seven edits to a small three-module program (add a function with a lambda, add a lambda to one, add a class, add a generic
use, add a function-pointer type, insert a function before all others, edit a body) must change only the lines of the function edited. Line numbers in location
strings (`"m1.texel:9"`) do move with an edit and rebuild that file's own unit, as they must; the test normalises them.

## The Nim compiler is gone (2026-12-24)

The compiler began as a Nim program, which was the bootstrap stage and the reference the texel stages were compared with. It was retired in steps
(`docs/NIM_RETIREMENT.md` has the story): the compiler is built from the seed `bootstrap/texelc.c`, the test runners are texel programs, and the Nim
compiler's verdicts are frozen as hashes in `tests/golden/`. The Nim sources were deleted after the full suite and a Windows run passed without Nim.
They stay reachable at the commit tagged `nim-last` (`git show nim-last:compiler/check.nim`); comments in `selfhost/` and older text in `docs/` that say
"a port of compiler/x.nim" or name a `*_same.sh` script point there.

## The compiler in texel (`selfhost/`)

`selfhost/` holds the front end, checker, C backend and driver written in texel (`texelc`), and the language server (`langserver.texel`, answering from the same front end and the doc model, on top of `std/lsp`); `docs/SELFHOST.md` has the plan and what is left.
Each stage is checked by a test, so the stages cannot drift apart unnoticed:

| Stage                                                                    | Test                                                                         | Checks                                                                                                                                                                             |
|--------------------------------------------------------------------------|------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| lexer, parser, printer, modules, checker (IR), C backend, REPL, debugger | `golden.py`                                                                  | SHA-256 of each stage's output per file against `tests/golden/*.txt`, recorded while the Nim compiler agreed (`nim-last`); `--update` records new results after an intended change |
| lexer, parser, printer                                                   | `roundtrip` and `syntax_cases` (`selfhost/*.texel`)                          | print then parse gives the same tree, on all of `std/`, `selfhost/` and the tests                                                                                                  |
| layout                                                                   | `layout.sh`                                                                  | the `_Static_assert`s of `layout-check` compile against `rt.h`, for texel's own structs and for every C struct or union an import brought in                                       |
| interpreter, jit                                                         | `programs.texel`, configs "interpreter" and "tcc jit"                        | every test program's output and exit status under `texelc run --interp` and `--jit`                                                                                                |
| `--lib`                                                                  | `export.sh`                                                                  | the header, and that Python and a C program can call the library                                                                                                                   |
| the seed                                                                 | `seed.sh`                                                                    | `bootstrap/texelc.c` builds with a plain C compiler, and the compiler it makes reaches the same fixpoint as the current sources                                                    |
| whole compiler                                                           | `bootstrap.sh`                                                               | stage 1 and stage 2 emit identical C, and stage 2 and stage 3 are the same binary                                                                                                  |
| every feature                                                            | `tests/texelc/*.texel` and `tests/programs/*.texel` through `programs.texel` | the same output compiled (sanitizers, portable, clang, mingw under wine), interpreted and jitted                                                                                   |

`selfhost/coro.texel` is such a feature's lowering pass: it turns a checked `gen fn` body into a frame class and a `resume`
function over the ordinary IR (see "Built so far" under Concurrency in `docs/DESIGN.md`), so the backends, the interpreter, the
JIT and the debugger did not change.

When you change the language, change `selfhost/`, the tests and the docs in the same commit and run `tests/run.sh` (add `--quick` for the first configuration only). An intended
change to what a stage prints needs `python3 tests/golden.py --update`, in the same commit and said in its message.
