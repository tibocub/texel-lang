# Retiring the Nim compiler

The Nim compiler in `compiler/` has been frozen since 2026-12-22: nobody edits it, and the compiler and interpreter we ship are the ones written in texel
(`selfhost/`, built from the seed `bootstrap/texelc.c` by `make`, no Nim needed). This is the list of everything that **still runs Nim**, what it is for, what
replaces it, and in which order to do it. Nothing is deleted before the last line of this list is done; then `compiler/` and `tests/*.nim` can go (git keeps them).

## What still needs Nim (checked 2026-12-24)

| # | What | Why it needs Nim | Replacement | Size |
|---|------|------------------|-------------|------|
| 1 | `tests/run.sh` lines 6-8 | builds `build/programs`, `build/roundtrip`, `build/syntax_cases` and `build/texel` with `nim c` | build them with `texelc` (after 2) | 3 lines |
| 2 | **The test runners** `tests/programs.nim` (155 lines), `tests/roundtrip.nim` (39), `tests/syntax_cases.nim` (112) | they are Nim programs | rewrite in texel on a small `std/testing` (below) | 3 programs |
| 3 | `tests/bootstrap.sh` stage 0 | stage 1 is built by `build/texel`; `c0` (Nim's C for the compiler) is compared with `c1` | stage 1 = `make` from the seed; keep the stage 2 = stage 3 fixpoint check and `tests/seed.sh` | 1 script |
| 4 | **The `*_same` comparisons**: `lexer_same`, `parser_same`, `printer_same`, `modules_same`, `check_same` (+ `.py`), `backend_same` (+ `.py`), `macros_same`, `repl_same`, `debug_same` | each compares texelc with the Nim compiler as the reference | frozen reference results (see decision D1) | 9 scripts, 2 py |
| 5 | The helper programs of those comparisons: `selfhost/{tokens,astdump,printdump,modulesdump,checkdump,ccdump,cimportdump}.texel` | built by `build/texel` so the stages can be run alone | build with `texelc`; they stay useful to record the frozen results | 7 programs |
| 6 | **Tests whose subject is the Nim binary**: `tests/repl.sh`, `tests/debug.sh`, `tests/export.sh` (first half), `tests/build_script.sh`, `tests/threads.sh:44` | they run `build/texel repl`, `build/texel dbg`, ... to test the Nim REPL and debugger | point them at `build/texelc` (`repl_same` and `debug_same` already prove it behaves the same on 6 sessions and 8 scripts) | 5 scripts |
| 7 | `tests/layering.sh` | checks the layering rules by grepping `compiler/*.nim` | the same rules over `selfhost/*.texel` | 1 script |
| 8 | `docs/` and `selfhost/*.texel` comments | say "port of compiler/x.nim", "frozen", "checked against the Nim compiler" | rewrite when the above is done; the comments about origin can stay as history | docs |
| 9 | **`std/` and `selfhost/` must use the old syntax** where the Nim compiler reads them (`std/prelude.texel`, and everything the `*_same` tests parse) | the Nim parser cannot read the new syntax | disappears with 4: std may then use `|`-less arms, short type names, braces, slices | a rule |

## What does NOT need Nim (do not count it)

- `make`, `tests/seed.sh` and the GitHub workflow build and check the compiler from the seed with a plain C compiler.
- `bench/run.py` and `bench/programs/*.nim` use Nim as one of the **languages benchmarked against** (texel, C, Nim, Lua). That needs the `nim` tool only when
  you ask for that column; it is not our compiler.
- Everything else under `tests/` (`layout.sh`, `threads.sh` apart from line 44, `fs_python.sh`, `tools.sh`, `verify.sh`, `scaling.sh`, `compiler_leaks.sh`,
  `fuzz_arith.py`, `sat_reference.py`) already runs `build/texelc`.

## What a texel test tool needs (`std/testing`)

`tests/programs.nim` is the only runner that does real work. What it uses, and what `std` has now:

| needs | now |
|-------|-----|
| run a command, get **stdout, stderr and the exit status separately** | `os.run` (status only) and `os.capture` (stdout only): add `proc.run(cmd) -> Output { out, err, code }` (the Nim runner does it with `2> file`; the same works in texel) |
| environment for one command (`ASAN_OPTIONS=...`, `WINEDEBUG`) | `os.getenv`; setting is by prefixing the command: no new feature |
| read the `# expect:` header lines of a file | `os.read_file`, `str` functions: fine |
| temp directory, list files | `fs` has `list_dir`, `mkdir_all`, `remove_all`; add `temp_dir()` if missing |
| a suite with counters, a failure report, an exit status | new, ~40 lines: `Suite.check(name, ok, detail)`, `Suite.finish()` |
| compare against a recorded result, or record it | new: `golden(name, text)` with `--update` (D1) |

So `std/testing` is small: `Output`, `run`, `Suite`, `golden`. The runners then become ordinary texel programs in `tests/` (built by `texelc`, run by `run.sh`),
and a program's own tests can use `Suite` too (`test "name" { ... }` stays a library macro, as decided).

## Decision D1: what replaces the Nim compiler as the reference?

The Nim compiler is only useful as a reference **for the corpus we have today** (354 files in `docs/examples`, `tests/programs`, `std`, `selfhost`). Options:

- **A. Frozen hashes (recommended).** One last run of the Nim compiler records, for each file and each stage, a SHA-256 of its output in `tests/golden/<stage>.txt`
  (about 350 lines per stage, a few tens of KB in all). The comparisons then check `texelc` against the hashes. The full outputs are too big to commit
  (tokens 5.7 MB, AST 4.2 MB, IR about 100 MB, C about 170 MB). Hash the C with `--no-line` and the IR as it is: neither depends on line numbers. When a change
  in `selfhost/` or `std/` changes output **on purpose**, `tests/golden.sh --update` re-records the hashes from `texelc`; from then on they are regression tests,
  not an independent reference. For the stages where the output is large we keep the stronger checks that need no reference: compiled = interpreted = jitted
  on 1,600+ program runs, the `+opt` configurations, the IR verifier, the compiler building itself to a fixpoint, the sanitizer and leak builds.
- **B. Drop the comparisons** and rely on those stronger checks alone. Simplest; loses the check that the lexer, parser and printer still read every file the
  same way they did when the port was verified.
- **C. Keep Nim installable as an optional reference** (`tests/run.sh --with-nim`). Keeps the dependency alive in everyone's head: not recommended.

## Done so far

- **2026-12-24, D1 = A (frozen hashes).** With every `*_same` comparison passing on the tree of the commit tagged `nim-last` (lexer 374 files, parser 401, printer, modules 328,
  check 182, backend 182, macros 7, repl 6, debug 8: 0 differ), `tests/golden.py --update` recorded 2,200 SHA-256 results in `tests/golden/*.txt`, and
  `python3 tests/golden.py` checks them (4 minutes: it rebuilds the dump programs and runs each of them per file). The recorded set is a little larger than what
  Nim agreed with: it also holds the outputs for files the Nim compiler rejected or does not know (error samples, new std modules), which only say "texelc still
  prints this". `macros_same` has no golden: those 7 programs carry `# expect:` lines that the program matrix checks on every configuration.
- Not yet wired into `tests/run.sh` (it still runs the `*_same` scripts): that happens with step 4 of the order below.

## Order

1. D1 decided. Run the Nim compiler **one last time** to record the hashes (A) from the current tree, and keep a git tag `nim-last` on that commit.
2. `std/testing` (+ `temp_dir` if needed), then port `programs`, `roundtrip`, `syntax_cases` to texel and make `run.sh` build them with `texelc`. Run old and new
   runners side by side once: same check counts, same failures.
3. Point the REPL, debugger, export, build-script and thread tests at `build/texelc` (6); port `layering.sh` to `selfhost/` (7).
4. Replace each `*_same` with its golden check (4, 5); change `bootstrap.sh` stage 0 to the seed (3).
5. `tests/run.sh` and CI have no `nim` in them. Full suite once, Windows once. **Only then** may `compiler/` and `tests/*.nim` be deleted.
6. After deletion: drop the old-syntax rule for `std/` and `selfhost/` (9), rename the roughly 900 old type spellings and make error messages print `u8` instead of
   `uint8_t`, regenerate the seed, update the docs (8).
