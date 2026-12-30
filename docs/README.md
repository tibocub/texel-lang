# texel: build, try, read

texel is a high-level language with indentation blocks that compiles to portable C11, runs in an interpreter (REPL, debugger) and can be
JIT-compiled with TinyCC. The same program gives the same result in all three. It calls C libraries directly and exports itself as a C
library. The compiler is written in texel.

## Build

You need a C compiler, `make`, libffi with its header (`libffi-devel` / `libffi-dev`) and the clang-c headers (`clang-devel` / `libclang-dev`).
The last one is only to compile: libclang itself is loaded when a program imports a C header.

    make                       # builds build/texelc from bootstrap/texelc.c (about 10 s at -O0, no Nim needed)
    make test                  # the quick test suite (about 20 minutes)

`bootstrap/texelc.c` is generated: it is the compiler's own C. `make seed` writes a new one with the compiler you just built, and
`tests/seed.sh` checks that it is current. **No test needs Nim any more** (see `NIM_RETIREMENT.md`): `tests/run.sh` builds the compiler from the seed, the test
runners are written in texel (`tests/programs.texel`, `selfhost/roundtrip.texel`, `selfhost/syntax_cases.texel`, on `std/testing`), and the results the Nim
compiler used to be the reference for are frozen as hashes in `tests/golden/` (`python3 tests/golden.py`). The Nim compiler and the old `*_same.sh` scripts are deleted (tag `nim-last` keeps them: `git show nim-last:compiler/check.nim`).

## Running the tests (and why it takes a while)

`tests/run.sh` prints a table at the end of where the time went (also kept in `build/run-times.txt`). On the 4-thread laptop CPU it was written on, `--quick`
takes about 12 minutes cold and the full run with Windows about half an hour; nearly all of it is C compiling. What helps:

- **ccache** (used automatically when installed; `TEXEL_NO_CCACHE=1` turns it off): the driver compiles with `-c` apart from the link so the compile is cached. A
  rebuild of the compiler with unchanged C goes from 97 s to 2 s, a program from 0.4 s to 0.1 s.
- `tests/run.sh --only=golden,bootstrap` runs just those steps (after the builds). Use it after a fix instead of the whole suite.
- The program matrix runs one runner per core. `--quick` runs the first configuration only.

## Try it

    build/texelc run docs/examples/01_basics.texel         # compile with cc and run
    build/texelc run --interp FILE                         # the interpreter, no C compiler needed
    build/texelc run --jit FILE                            # TinyCC in memory (optional: tools/build-libtcc.sh PATH_TO_TINYCC)
    build/texelc same FILE                                 # run all three and require identical output
    build/texelc repl                                      # interactive; `:help` lists the commands, `:c NAME` shows a function's C
    build/texelc dbg FILE                                  # the debugger on the interpreter; `texelc debug FILE` starts gdb
    build/texelc build --lib FILE                          # libNAME.so and NAME.h for C, Python and other FFIs
    build/texelc emit-c FILE                               # read the C it generates
    build/texelc run --safe FILE                           # the sanitizers, the leak check with sites and the IR rules in one switch (docs/SAFETY.md)
    build/texelc check --unsafe-report FILE                # every `unsafe` block, to audit
    build/texelc check FILE                                # errors only, one line each (file:line:col: error: ...), silent when fine
    build/texelc fmt [--check] [--wrap N] FILE...          # the style, in place; --check says which files would change; --wrap breaks long lines
    build/texelc doc FILE [--format text|md|html|man|json]        # the documentation written in the `##` comments (docs/DOCGEN.md); doc.gen(x) prints it from a program
    build/texelc test --doc FILE...                        # run the examples of those comments, compiled and interpreted, and check their `# expect:` lines
    build/texelc tokens|ast|expand FILE                    # what the lexer, the parser and the macros make of a file (glass box)
    build/texelc lsp                                       # a language server on stdin and stdout: diagnostics, hover, definition, outline, completion, signatures, formatting (docs/IDE.md)
    build/texelc run --target wasm FILE                    # WebAssembly: emscripten's emcc builds it, node runs it
    build/texelc build --target wasm FILE -o app.html      # or app.js (+ app.wasm) for node and browsers
    build/texelc run --target windows FILE                 # mingw-w64 builds it, wine runs it (cross-checking Windows without Windows)

`run` compiles the C at `-O1` (quick to start); `build` uses `-O2` (the binary you keep) unless you pass `-O N`.

## Editors

`editors/vscode` is a VS Code extension (syntax highlighting, comment toggling, indentation rules): copy it to `~/.vscode/extensions/texel` or run
`code --extensionDevelopmentPath editors/vscode`. `editors/vim` has the Vim and Neovim syntax and file-type detection: copy its folders into `~/.vim`
(or `~/.config/nvim`). For error markers, point the editor's build or lint command at `texelc check FILE`: its output is the `file:line:col: error:` form
that editors and `make` already parse.

`texelc fmt` fixes whitespace (trailing spaces, line ends, blank-line runs, the final newline) and the spaces between the tokens of a line (after `,`
and `:`, around binary operators, none inside brackets or before `,`); a space that is already there is kept where it may be alignment, and `*` and
`&` are left alone (a product, a pointer type and a dereference look the same to a token reader). `--wrap N` breaks a line longer than N after a
comma inside a bracket, onto a line indented four more. It works on tokens and the text between them, so every comment stays exactly where it is, and
before it returns a file it checks that the new text lexes to the same tokens and parses to a tree that prints identically to the old one: a run
cannot change a program (a file that does not parse gets the whitespace rules only).

## Documents

| File               | What it is                                                                                                                                                                                |
|--------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `examples/`        | fourteen programs, one per feature group, each with the output it must print; the tests run them                                                                                          |
| `FEATURES.md`      | everything that is not plain C, with the C it stands for                                                                                                                                  |
| `DESIGN.md`        | decisions and their reasons: syntax, memory model, concurrency, macros, interop, JIT                                                                                                      |
| `ARCHITECTURE.md`  | the pipeline, the typed IR, how backends stay equal, which test guards which stage                                                                                                        |
| `AST.md`           | the syntax-tree conventions macros see                                                                                                                                                    |
| `SAFETY.md`        | what "memory safe" means for texel, what Zig, Odin, D, Pony, ARC, Checked C, Cyclone, Fil-C, V and Miri did, the `--safe` switch and the plan                                             |
| `MEMORY_SAFETY.md` | proposal: what safety can be promised, the steps from counted to manual memory, the holes measured today, warnings, the order of work                                                     |
| `REGIONS.md`       | deferred design: regions, memory checked at compile time without counts or a collector, after Goose                                                                                       |
| `BORROWING.md`     | holes found at the C boundary and in recursion, and features to take from other languages                                                                                                 |
| `MEMORY_MODEL.md`  | how Goose manages memory, what of it is portable, and a proposal without a borrow checker                                                                                                 |
| `GOOSE_IDEAS.md`   | array kinds and operations worth taking from Goose, and what slows Texel's C down                                                                                                         |
| `CONCURRENCY.md`   | design (not built): tasks on fibers, threads, targets, and why                                                                                                                            |
| `FROM_C.md`        | what stays C, what differs, what happens without you writing it                                                                                                                           |
| `APPS.md`          | the friction log: what got in the way while writing real programs (the standard library too), and what was done about it                                                                  |
| `SPEC.md`          | the precise rules, one topic at a time (names and mutability, scope, visibility, closures), each tested; "as in C11 §x" where texel equals C                                              |
| `SYNTAX_NEXT.md`   | the syntax we agreed on (built 2026-12-24), as the reviewable proposal file it started as (blocks, `;`, braces, match arms, strings, `if let`, slices, privacy)                           |
| `DOCGEN_STUDY.md`  | what rustdoc, Go, Nim, Julia, Elixir, Dart, Zig, JSDoc/TSDoc, odoc, Javadoc and Doxygen do for doc comments, from their own pages, and what we take                                       |
| `TYPE_STUDY.md`    | types as values: what Zig, Nim, Odin, Jai, Rust, Go and Mojo do (Zig, Rust and Go run here), what texel has and lacks, and a staged proposal for `type` and compile-time type information |
| `IDE.md`           | editors: what `texelc lsp` does and how to set it up, what Clojure/CIDER, SLIME, Pharo and IntelliJ do that texel could take, and a plan, by value for cost                               |
| `DOCGEN.md`        | the doc generator: `##` comments, the model, the REPL's `doc.gen`, HTML / Markdown / LaTeX / man page / JSON output, editor support; with a worked example in `doc_example/`              |
| `SURVEY.md`        | what Zig, Odin, D, Go, Pony, Objective-C/Swift and others did, what texel has and lacks (tested), and the checklist of syntax decisions to take before the parser changes again           |
| `CYCLES.md`        | reference counting and cycles: what leaks, `weak[T]`, what other languages do                                                                                                             |
| `DEBUGGING.md`     | the debugger, the REPL's `:break`, gdb pretty-printers, sanitizers, and `--stats`, `prof` and `--time` for finding what is slow                                                           |
| `BENCHMARKS.md`    | 13 programs in texel, C, Nim and Lua, the measured costs, what they found, the scaling check, how to run them                                                                             |
| `SELFHOST.md`      | how the compiler is written in texel and checked against the Nim one                                                                                                                      |

## Known limits

- Cycles of counted objects are freed by a cycle collector (not at a fixed time: `collect_cycles()` runs it now, `-D TX_LEAKCHECK` runs it at exit); a program whose live data is one big cyclic graph pays about 15% for it (`--no-cycles` turns it off). A `drop` method of an object in a cycle must not touch the other objects of the cycle (`CYCLES.md`).
- Tested on Linux (gcc and clang) and, as a cross build under wine, on Windows (mingw). macOS and FreeBSD have a CI job that builds the seed and runs a
  program (written, not run yet); Android and iOS are untested. `Makefile` takes `CPPFLAGS`, `LDFLAGS` and `LIBS` for systems that keep libffi and LLVM elsewhere.
- Expressions nest at most 200 levels and chain at most 500 operators in a row (parser limits).

## Licence

MIT (`LICENSE`). TinyCC is LGPL: texel loads `libtcc` at run time when you ask for `--jit` and never links, embeds or ships it.

- [`STREAMS.md`](STREAMS.md): design of streams (not built).
- [ROADMAP.md](ROADMAP.md): what is next and what is put off.
