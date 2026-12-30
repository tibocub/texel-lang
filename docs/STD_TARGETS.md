# Standard library across targets: the contract

**Status: a proposal to adopt, written 2026-12-28.** texel is experimental and promises nothing across *versions* of the language: breaking
changes are expected. What this document fixes is the other axis, **compatibility across targets**: the same texel program, on Linux,
Windows, macOS, the BSDs and wasm (and, later, bare metal), should do the same thing, or say clearly why not.

## The contract

Every public function or type of `std/` is in exactly one of three classes for each supported target.

| Class      | Meaning                                                                                                                                                                                               | What the user sees                                   |
|------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------|
| **same**   | Identical observable behaviour: the same results, the same `ErrorKind`, the same text. Tested on every target that has a test run.                                                                    | nothing to know                                      |
| **tagged** | The behaviour differs in a way that is written down in the item's `##` comment (a `# Targets` paragraph), and the difference can be tested for (`@windows`, `@posix`, `@macos`, `@wasm`, `@threads`). | one sentence in the docs; code can branch on the tag |
| **absent** | The target cannot do it. The program **does not compile** (or the function returns an error value that says so), with a message that names the target and the alternative.                            | an error at build time, never a silent no-op         |

Rules that follow:

1. **No silent degradation.** A function that cannot do what its name says on a target is *absent* there. It must not quietly do something weaker. (Known violation today: `spawn_thread` without SharedArrayBuffer on wasm runs its work at once. See STD_STUDY.md section 4 and decision D4.)
2. **Errors are portable.** Every failure carries an `ErrorKind` that means the same on every target, and keeps the raw OS code beside it for people who need it. A new module does not return a bare `-1`, a bare string or a bare `errno`.
3. **Text is bytes, UTF-8, `\n`.** `std` never converts line endings, never uses a locale, and treats paths as UTF-8 text even where the OS uses UTF-16 (Windows does the conversion inside `std/fs`).
4. **Differences live in one place.** A per-OS body is a tagged function next to its sibling in the same file (as `std/fs` does with `@posix` and `@windows`), never a scattering of `if windows` through callers.
5. **Each module states its targets.** The `##` comment at the top of a module has a `# Targets` paragraph; `texelc doc` already renders `##` comments, so the table in the docs is generated, not typed twice.
6. **A module is done when its tests pass on the matrix** (below), not before.

## Where std stands today (measured 2026-12-28)

Modules with **no** target tags (portable by construction, because they use only the language and the prelude):
`arena ast build colors date doc fmt gc json markdown math prelude process random readline repl sha256 stream str task terminal testing utf8 xxhash yaml`.
("No tags" is a statement about a module's own text, not a promise: nothing states whether a wasm page can start a process, or read a terminal.
`process`, `readline` and `terminal` each need an honest `# Targets` line.)

Modules with per-target bodies (count of tagged declarations):

| Module                     | Windows     | POSIX  | macOS | wasm | threads | Note                                                                                               |
|----------------------------|------------:|-------:|------:|-----:|--------:|----------------------------------------------------------------------------------------------------|
| `fs`                       | 30          | 24     | 2     |      |         | files, directories, links, modes, atomic write; macOS differs for `mkdtemp` and modification times |
| `term`                     | 5           | 14     |       |      |         | raw mode and size of the console                                                                   |
| `net`                      | 2           | 2      |       | 1    |         | TCP                                                                                                |
| `http`                     |             |        |       |      |         | over `net`: whatever `net` runs on (no wasm); `https://` also needs `curl` on the machine          |
| `os`, `path`, `cli`, `lsp` | 2 to 3 each | 1 to 3 |       |      |         |                                                                                                    |
| `time`                     | 1           |        |       |      |         |                                                                                                    |
| `thread`                   |             |        |       |      | 3       | real threads need `-pthread` on wasm and a cross-origin-isolated page                              |

What has actually been run (evidence, not promise):

| Target                                                            | How                                               | Result                                                                                                     |
|-------------------------------------------------------------------|---------------------------------------------------|------------------------------------------------------------------------------------------------------------|
| Linux x86_64, gcc and clang, interpreter, JIT                     | `tests/run.sh` programs matrix (7 configurations) | all pass                                                                                                   |
| Windows (mingw-w64)                                               | wine, whole program matrix                        | passed at the last Windows round (not repeated since the type-argument work); **native Windows never run** |
| wasm (emscripten, node)                                           | `TEXEL_WASM=1 ./build/programs --only=emcc`       | 161 programs pass, apart from those needing real threads or sqlite; **no browser run**                     |
| FreeBSD 15.2                                                      | `tests/freebsd.sh`, a real VM                     | **209 of 209** programs pass (those that import a C header or only make sense on Windows are left out)     |
| aarch64, 32-bit arm, riscv64, big-endian ppc64, s390x, 32-bit x86 | `tests/cross.sh`, qemu-user                       | pass (programs that import C headers are skipped)                                                          |
| macOS (x86_64, aarch64)                                           | `zig cc`, build only                              | builds; **never run**                                                                                      |
| Android, iOS, bare metal, WASI                                    |                                                   | **not tried**                                                                                              |

## What is missing to make the contract real

- The `# Targets` paragraph in each module and a generated table (nothing is written yet).
- A list, per module, of the tests that cover each target, so "same" means "tested", not "believed". A small `tests/std_matrix` file mapping module to
  programs would do; the run scripts already take program names.
- The three honest gaps above (`spawn_thread` on wasm, `process` and `fs` on wasm, `random` not secure) turned into *absent* or *tagged* entries.
- A decision on what `absent` looks like for a whole module: a compile error at `import std/net` on a target without sockets, versus an error on first use.
  Proposed: at the import, because the failure comes early and names the target.
