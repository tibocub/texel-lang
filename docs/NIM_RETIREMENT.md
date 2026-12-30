# Retiring the Nim compiler

The Nim compiler in `compiler/` has been frozen since 2026-12-22: nobody edits it, and the compiler and interpreter we ship are the ones written in texel
(`selfhost/`, built from the seed `bootstrap/texelc.c` by `make`, no Nim needed). This is the list of everything that **still runs Nim**, what it is for, what
replaces it, and in which order to do it. Nothing is deleted before the last line of this list is done; then `compiler/` and `tests/*.nim` can go (git keeps them).

## What still needs Nim (checked 2026-12-24)

| # | What                                                                                                                                                                                                         | Why it needs Nim                                                                                | Replacement                                                                                                               | Size                                          |
|---|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------|-----------------------------------------------|
| 1 | `tests/run.sh` lines 6-8                                                                                                                                                                                     | builds `build/programs`, `build/roundtrip`, `build/syntax_cases` and `build/texel` with `nim c` | build them with `texelc` (after 2)                                                                                        | 3 lines                                       |
| 2 | **The test runners** `tests/programs.nim` (155 lines), `tests/roundtrip.nim` (39), `tests/syntax_cases.nim` (112)                                                                                            | they are Nim programs                                                                           | rewrite in texel on a small `std/testing` (below)                                                                         | 3 programs                                    |
| 3 | `tests/bootstrap.sh` stage 0                                                                                                                                                                                 | stage 1 is built by `build/texel`; `c0` (Nim's C for the compiler) is compared with `c1`        | stage 1 = `make` from the seed; keep the stage 2 = stage 3 fixpoint check and `tests/seed.sh`                             | 1 script                                      |
| 4 | **The `*_same` comparisons**: `lexer_same`, `parser_same`, `printer_same`, `modules_same`, `check_same` (+ `.py`), `backend_same` (+ `.py`), `macros_same`, `repl_same`, `debug_same`                        | each compares texelc with the Nim compiler as the reference                                     | frozen reference results (see decision D1)                                                                                | 9 scripts, 2 py                               |
| 5 | The helper programs of those comparisons: `selfhost/tokens.texel`, `selfhost/dump.texel` (astdump, printdump, modulesdump, checkdump and ccdump merged into one program, 2026-12-24) and `cimportdump.texel` | built by `build/texel` so the stages can be run alone                                           | build with `texelc`; they stay useful to record the frozen results                                                        | 7 programs                                    |
| 6 | **Tests whose subject is the Nim binary**: `tests/repl.sh`, `tests/debug.sh`, `tests/export.sh` (first half), `tests/build_script.sh`, `tests/threads.sh:44`                                                 | they run `build/texel repl`, `build/texel dbg`, ... to test the Nim REPL and debugger           | point them at `build/texelc` (`repl_same` and `debug_same` already prove it behaves the same on 6 sessions and 8 scripts) | 5 scripts                                     |
| 7 | `tests/layering.sh`                                                                                                                                                                                          | checks the layering rules by grepping `compiler/*.nim`                                          | the same rules over `selfhost/*.texel`                                                                                    | 1 script                                      |
| 8 | `docs/` and `selfhost/*.texel` comments                                                                                                                                                                      | say "port of compiler/x.nim", "frozen", "checked against the Nim compiler"                      | rewrite when the above is done; the comments about origin can stay as history                                             | docs                                          |
| 9 | **`std/` and `selfhost/` must use the old syntax** where the Nim compiler reads them (`std/prelude.texel`, and everything the `*_same` tests parse)                                                          | the Nim parser cannot read the new syntax                                                       | disappears with 4: std may then use `                                                                                     | `-less arms, short type names, braces, slices | a rule |

## What does NOT need Nim (do not count it)

- `make`, `tests/seed.sh` and the GitHub workflow build and check the compiler from the seed with a plain C compiler.
- `bench/run.py` and `bench/programs/*.nim` use Nim as one of the **languages benchmarked against** (texel, C, Nim, Lua). That needs the `nim` tool only when
  you ask for that column; it is not our compiler.
- Everything else under `tests/` (`layout.sh`, `threads.sh` apart from line 44, `fs_python.sh`, `tools.sh`, `verify.sh`, `scaling.sh`, `compiler_leaks.sh`,
  `fuzz_arith.py`, `sat_reference.py`) already runs `build/texelc`.

## What a texel test tool needs (`std/testing`)

`tests/programs.nim` is the only runner that does real work. What it uses, and what `std` has now:

| needs                                                                | now                                                                                                                                                                      |
|----------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| run a command, get **stdout, stderr and the exit status separately** | `os.run` (status only) and `os.capture` (stdout only): add `proc.run(cmd) -> Output { out, err, code }` (the Nim runner does it with `2> file`; the same works in texel) |
| environment for one command (`ASAN_OPTIONS=...`, `WINEDEBUG`)        | `os.getenv`; setting is by prefixing the command: no new feature                                                                                                         |
| read the `# expect:` header lines of a file                          | `os.read_file`, `str` functions: fine                                                                                                                                    |
| temp directory, list files                                           | `fs` has `list_dir`, `mkdir_all`, `remove_all`; add `temp_dir()` if missing                                                                                              |
| a suite with counters, a failure report, an exit status              | new, ~40 lines: `Suite.check(name, ok, detail)`, `Suite.finish()`                                                                                                        |
| compare against a recorded result, or record it                      | new: `golden(name, text)` with `--update` (D1)                                                                                                                           |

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

## Done so far (2026-12-24)

| # |                                        | state                                                                                                                                                                                                                                         |
|---|----------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| 1 | `tests/run.sh` builds with `nim c`     | **done**: it runs `make` (the seed), builds the current sources with that compiler, then the runners with `texelc`                                                                                                                            |
| 2 | the three Nim test runners             | **done**: `tests/programs.texel` (on `std/testing`), `selfhost/roundtrip.texel`, `selfhost/syntax_cases.texel` (imports `selfhost/` modules, so they live there). The old ones are still in the tree, unused                                  |
| 3 | `tests/bootstrap.sh` stage 0           | **done**: stage 1 is `build/texelc`; stage 1 and 2 must write identical C, and stage 2 and 3 must be the same binary                                                                                                                          |
| 4 | the nine `*_same` comparisons          | **done**: replaced by `python3 tests/golden.py` (2,200+ SHA-256 results recorded at the tag `nim-last` while all nine passed). `macros_same` has no golden: its 7 programs carry `# expect:` lines. The scripts are still in the tree, unused |
| 5 | the `*dump.texel` helpers              | still used, built by `texelc` (`golden.py` builds them)                                                                                                                                                                                       |
| 6 | tests whose subject was the Nim binary | **done**: `repl.sh`, `debug.sh`, `export.sh`, `build_script.sh`, `threads.sh` now run `texelc`                                                                                                                                                |
| 7 | `tests/layering.sh`                    | **done**: same rules over `selfhost/`                                                                                                                                                                                                         |
| 8 | docs                                   | partly: `docs/README.md`, `ARCHITECTURE.md`, `FEATURES.md`, CI comment                                                                                                                                                                        |
| 9 | std and selfhost in the old syntax     | **lifted** for new code: the rule is now "only what the committed seed has"                                                                                                                                                                   |

What porting found (real gaps, now fixed in `selfhost/`, none of them in the Nim code):

- `texelc build [STEP]` (a directory's `build.texel`) and `texelc jit-available` did not exist; only the Nim binary had them.
- The REPL did not recompile a changed C file (`import c "live.c"`): `tests/repl.sh` passed only against the Nim REPL.
- Three diagnostics only the Nim checker had: a spread in a call, the "define it with `fn +(a: P, b: P)`" hint, and a field that is already in the base class
  (the last one was an error in Nim and **accepted silently** by `texelc`). The `error_*` programs in `tests/programs/` had only ever been run by the Nim compiler.
- The printer wrote `let  = $value` for a spliced name and nothing for an empty arm body (`if let` without `else`): `tests/run.sh` ran the round trip but
  ignored its exit status, so it never failed. It is now a real check over all of `selfhost/` and `tests/texelc/` too.
- A module with a variable named like one of its imports (`std/fs` has `path` parameters and imports `std/path`) lost that import for plain-name lookup, so a
  program importing both `std/os` and `std/fs` failed on `join_path` (`tests/texelc/modules_shadowed_import.texel`).
- The program matrix no longer runs every program through two compilers (the Nim one and `texelc`), so the number of checks is lower; `gcc -O2 portable` and
  `clang` now run through `texelc` as well.

Still to do: delete `compiler/`, `tests/*.nim`, `tests/*_same.*`, the `bench/` Nim column stays. See the order below.

## Order (all steps but the last are done)

5. **Done (2026-12-24).** The full `tests/run.sh` with Windows under wine, with a fake `nim` that fails when called: 1,651 matrix checks pass, the golden check,
   bootstrap fixpoint, leak, thread and tool tests pass. Then `compiler/`, `tests/*.nim` and the `*_same.*` scripts were deleted (the tag `nim-last` has them).
   Windows found real bugs the Nim runner never saw: mingw's `c.long` is 32 bits, a thread program needs libwinpthread linked statically, `std/time` had no
   Windows clock, `std/os` flushed through a macro that is a function call in mingw's headers.
6. **Done (2026-12-24).** The short names are the canonical spelling in the sources (1,170 renames in 143 files, found by a scanner that skips strings and
   comments), in messages and in the IR dump; the C spelling lives in `ty_cname` and the generated C is unchanged: the IR and C dumps of 429 programs are
   byte-identical before and after. Comments in `selfhost/` that say "a port of compiler/x.nim" stay as history.
