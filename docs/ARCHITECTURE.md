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
- The checker lowers a `match` with guards in two phases (`match_select`, then the usual chain on the arm number held in a temporary): see `match_expr` in `check.texel`.
- Names and field privacy are one pass over the merged tree (`modules.texel`, `walk_names`): the same rule for a `_name` and a `_field`.

## The runtime in one file or as its own object

`runtime/rt.h` is written once and has three forms, chosen by what the including file defines first (the comment at its top says the same):

| defined | what the file is |
|---|---|
| nothing | the default: the generated C and the whole runtime in one file, everything `static` |
| `TX_RT_SPLIT` | a unit of a program built in pieces: types, macros, `static inline` functions and *declarations*; no state, no function bodies |
| `TX_RT_IMPL` | the runtime's own unit (`#define TX_RT_IMPL 1`, `#include "rt.h"`): the state and the functions that are not `static inline` |

Inside rt.h a function that is not `static inline` is a `TX_RT_API` declaration followed by its body under `#if TX_RT_BODIES`, and a variable is
`TX_RT_VAR(decl)` or `TX_RT_VARI(decl, init)`. Hot helpers stay `static inline` in every unit; only state and slow paths are shared, so there is one cycle
collector, one leak counter and one string-buffer stack however many units a program has (a program split without this had a copy of each per unit, and the
collector crashed on objects another unit had registered).

`texelc build --split-rt` writes the program as one C file for `TX_RT_SPLIT` and links it with the runtime object, which is built once per set of
flags (compiler, `-O`, sanitizers, `-D`s, the features the program uses: tasks, net, threads, console) and kept in `$TEXEL_CACHE`, else `~/.cache/texel`, as
`rt-<hash>.o`; the hash covers rt.h's text, so a new runtime never meets an old object. Speed: no difference measured on 7 benchmarks at `-O2` (fib, sort,
hashmap, strings, binary_trees, lexer, dispatch). `tests/programs.texel` runs every test program in this form too (`--only=split`).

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

| Stage | Test | Checks |
|---|---|---|
| lexer, parser, printer, modules, checker (IR), C backend, REPL, debugger | `golden.py` | SHA-256 of each stage's output per file against `tests/golden/*.txt`, recorded while the Nim compiler agreed (`nim-last`); `--update` records new results after an intended change |
| lexer, parser, printer | `roundtrip` and `syntax_cases` (`selfhost/*.texel`) | print then parse gives the same tree, on all of `std/`, `selfhost/` and the tests |
| layout | `layout.sh` | the `_Static_assert`s of `layout-check` compile against `rt.h`, for texel's own structs and for every C struct or union an import brought in |
| interpreter, jit | `programs.texel`, configs "interpreter" and "tcc jit" | every test program's output and exit status under `texelc run --interp` and `--jit` |
| `--lib` | `export.sh` | the header, and that Python and a C program can call the library |
| the seed | `seed.sh` | `bootstrap/texelc.c` builds with a plain C compiler, and the compiler it makes reaches the same fixpoint as the current sources |
| whole compiler | `bootstrap.sh` | stage 1 and stage 2 emit identical C, and stage 2 and stage 3 are the same binary |
| every feature | `tests/texelc/*.texel` and `tests/programs/*.texel` through `programs.texel` | the same output compiled (sanitizers, portable, clang, mingw under wine), interpreted and jitted |

`selfhost/coro.texel` is such a feature's lowering pass: it turns a checked `gen fn` body into a frame class and a `resume`
function over the ordinary IR (see "Built so far" under Concurrency in `docs/DESIGN.md`), so the backends, the interpreter, the
JIT and the debugger did not change.

When you change the language, change `selfhost/`, the tests and the docs in the same commit and run `tests/run.sh` (add `--quick` for the first configuration only). An intended
change to what a stage prints needs `python3 tests/golden.py --update`, in the same commit and said in its message.
