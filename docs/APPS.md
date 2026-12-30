# Friction log

What got in the way while writing real texel programs (the standard library counts: it is texel). One line each, newest last, with what was
done. This is where the design decisions come from: a problem that shows up twice becomes a language or library change.

## Writing `std/fs` and `std/path` (December 2026)

| What happened | Cost | Status |
|---|---|---|
| A `match` arm must be one expression: no assignment, no `return` in a one-line arm. | Rewrote about a dozen arms as blocks or `return match ...`. | Fixed (2026-12-24): a one-line arm may assign, `return`, `break` or `continue`. |
| No `Result` helpers in the prelude (no `unwrap_or`, `is_ok`, `map`). Every test file wrote the same `failed`/`why`/`must` helpers. | ~20 lines per test. | Fixed: `is_ok`, `is_err`, `unwrap_or`, `map_err` (and `is_some`, `is_none`, `value_or`) are in the prelude. |
| `T?` is for classes only: `FileInfo?` does not exist, so an optional error inside a loop needed a helper function. | One helper (`_fill`). | Open, by design for now. |
| A `match open(...)` keeps the result (and so the file) alive until the end of the enclosing block, not of the match. | On Windows a file that is still open cannot be deleted: `remove_all` failed in the test. | Documented in `FEATURES.md` (`close()` it). Worth thinking about: release the scrutinee at the end of the match. |
| An `unsafe` block's value is its last expression; an `if/else` where only one branch calls a value-returning C function is an error. | Assign the call's result to a variable. | Open; the message is clear, the rule is surprising. |
| `S_IFMT` and friends are macros made of other macros: not importable. | Used the octal numbers. | Importer limit (libclang gives no value for them). |
| `-std=c11` hides POSIX (`lstat`, `fsync`, `st_mtim`, `mkdtemp`). | Importing `sys/stat.h` gave opaque structs and missing functions. | Fixed: `_POSIX_C_SOURCE=200809L` is defined by default off Windows. |
| A C struct with an array member (`char name[12]`) was opaque and could not be declared on the stack. | Blocked `stat`, `dirent`. | Fixed: array members read as a pointer to the first element; `var s: c_struct` and `zeroed(...)` work. |
| `errno` was not readable (and the interpreter's libffi calls overwrote it). | No error kinds. | Fixed: `rt_call(int, "tx_errno")`, saved after each call. |
| The interpreter's use-after-free check mistook memory that C allocated later (the buffer behind `readdir`) for a freed texel block: freed blocks were handed back to C at once, and the new C memory landed on their tombstone. | A correct program was reported as a crash, only with `--interp -D TX_LEAKCHECK`. | Fixed: freed blocks wait in a quarantine (like AddressSanitizer's). |
| `windows.h` cannot be imported by libclang (`__rdtsc` redefinition). | Cannot call Win32 directly. | Worked around: the C runtime's wide functions (`_wopen`, `_wstat64`, ...) cover everything but three calls, which are in `rt.h`. |
| Nothing says "this test only makes sense on Windows/POSIX". | Tests that call `symlink` failed under mingw. | Fixed: `# needs: posix` and `# needs: windows`. |

## Writing `xxsum` (December 2026)

`apps/xxsum/xxsum.texel`: an `xxhsum`-compatible tool (hash, `--tag`, `-c` check, seeds) plus `-r` and `--dups`. About 480 lines. `tests/xxsum.sh` runs 76
commands through the reference `xxhsum` and through `xxsum` and compares standard output and exit status (the reference's answers are in
`tests/xxsum/expected.txt`, so the test needs no `xxhsum`), and 11 more that only `xxsum` can do. It passes compiled with gcc and with clang, with
`--sanitize` and the leak check, with `--safe`, interpreted, and on PowerPC64, s390x (big-endian), AArch64, ARM, RISC-V and 32-bit x86 under qemu. Not run:
Windows, the JIT.

What the comparison found in the program (all fixed): `as u32` on a seed above 2^32 panicked where `xxhsum` truncates (`as%`); a CRLF list was read
more kindly than the reference reads it; and on big-endian CPUs every hash was wrong (see the byte-order tags in `docs/BENCHMARKS.md`).

| What happened | Cost | Status |
|---|---|---|
| A module name is hidden by a variable of the same name anywhere in the file: a parameter `path` in one function made `path.join_path` an "unknown name `path`" in another. The message does not say why. | Twenty minutes; renamed the parameter. | Fixed: the module is hidden in the function that declares the variable and nowhere else (it was the whole file), `tests/texelc/modules_shadow_scope.texel`. |
| `std/os` and `std/fs` both define `read_file` and `join_path`, and `std/cli` imports `std/os`, so a program using `cli` and `fs` has to qualify both (`import std/os as sys`). | Two aliases and a qualified call. | Fixed: the old file functions left `std/os`; the compiler and the tests use `std/fs` and `std/path`. |
| `opt(name, int, ...)` refuses a value outside 32 bits (`cli_set`), a leftover from when `int` was 32 bits wide. | The seed is read as a `str` and parsed by the program. | Fixed: the limit is `int`'s own (64 bits where `int` is), `tests/texelc/cli_big_int.texel`. `parse_int` also refused `-9223372036854775808`; it now covers all of i64. |
| No name for the largest `u64`, and the `u` suffix means `u32` (`18446744073709551615u` is an error). | `0xFFFFFFFFFFFFFFFFu64`. | Fixed: `u64.max`, `i32.min` and the like are constants of that type (`tests/texelc/int_limits.texel`). The `u` suffix stays C's (`unsigned int`); write `18446744073709551615u64`. |
| `exit(n)` inside the `cli` action leaves every counted object alive, which the leak check reports (28 "leaks": the command-line structures). | `main(args): int` returns the status instead. | By design (documented in `std/os`); worth a line in `std/cli`'s doc comment. |
| `texelc run FILE --tag x` takes `--tag` as its own option. | `--` before the program's arguments. | By design; the usage line of `run` could say so. |
| `texelc run --measure` fails on any program that uses the `cli` macro ("threads are not available in the interpreter ... macro cli failed while expanding"), `tests/texelc/cli_commands.texel` included. | Profiled by splitting the work by hand. | Fixed: a macro's compile-time program is never measured (`tests/tools.sh`). |
| `File.read(n)` allocates a zeroed buffer, reads into it, copies it into a new `str` and frees the buffer. Reading 1 GiB takes 0.32 s, hashing the same bytes 0.09 s, so `xxsum` takes 0.41-0.50 s on 1 GiB against 0.27-0.39 s for `xxhsum` (same peak memory, about 2 MB). | None for correctness. | Fixed: `File.read_into(buf, max)` fills your buffer, `Xxh*.update_bytes(p, n)` hashes it in place. Same system calls and system time as `xxhsum` now; what is left (0.10 s user against 0.05 s on 512 MiB) is the SSE2 XXH3 loop. |
| A standard-input `File` has to be made by hand (`File.new(fd: 0, path: "stdin")`, then `f.fd = -1` so it is not closed). On Windows stdin is in text mode, so a binary pipe would be changed. | Two helper lines; the Windows case is not handled. | Fixed: `fs.stdin()`, `fs.stdout()`, `fs.stderr()` (descriptor kept open on drop or close; binary mode on Windows, not run under wine yet). |
| A class field of an optional class type needs `= NULL` (`missing field b of Hasher`). | One word each. | Fine: the message says what to do. |

## Building blocks for `txpm` (December 2026)

`apps/txpm/` (its README says what is built; the entry point is `txpm.texel`, the modules and their tests are in `src/`) holds what a package manager needs before it can exist, each piece with its own test (`tests/txpm.sh`, every configuration of
`./build/programs`): `manifest.texel` (reads `package.yaml` over `std/yaml`, exact errors with line numbers) and `fetch.texel` (`file://` from disk, everything
else through `std/http`). The general parts were first written here and then moved to where other programs can use them: `std/sha256`, `std/yaml`, `std/http` (client
and server), `std/version`, `std/treehash` and `vendor/monocypher` (signatures, hashes, key exchange, encryption). `store.texel` keeps each package once under `<root>/store/<tree hash>-<name>-<version>/`, copied in through a temporary directory and
checked against the hash it must have (`TXPM_HOME`, `XDG_DATA_HOME` or `~/.local/share/txpm` is the root).

The local half of the package manager is built on top (see the friction table below): `lock.texel` (`package.lock`, a graph of `name@version#hash` with each package's own
table of names, written sorted so the same resolution writes the same bytes), `resolve.texel` (a project's `requires` turned into the lock and the text of `.txpm/deps.map`, which
the compiler reads: `FEATURES.md`, "Dependencies"), `edit.texel` (add or remove one entry of `package.yaml` as text, keeping comments and order) and `txpm.texel`, the command line:
`txpm install [NAME[@RANGE] --from DIR | --link DIR] [--as ALIAS] [--pin|--notify|--follow] [--relock] [-n]`, `remove`, `list`, `check`, with `-C DIR` for another project folder. There is
no package index yet, so a dependency says where it is: `from:` copies a folder into the store (its tree hash goes into the lock; the same version with other files is refused until
`--relock`), `link:` uses a folder where it is.
`index.texel` is the index format, pure and tested (`index_test`, `index_write_test`): the name rules (2 to 64 characters, lower-case ASCII, `-` and `_`, names equal without `-`/`_` are one name, a few reserved
words), the record of a published version (one JSON line: event, owner, name, version, tree hash, files with size and sha-256, targets, requires), the event log (`publish`, `yank`,
`unyank`; a version is never replaced), ed25519 signatures as hex next to each file, `meta.json`'s serial floor and `expires`, and the registry's half: `add_publish` (a valid name, the first publisher owns it and a
look-alike name is refused, files go to `blobs/aa/<sha256>` before the record, the file is signed again), `add_event`, `write_meta`.
`client.texel` reads an index (`client_test`): `file://`, `http://` or `https://` (curl), the base address and the 32-byte public key from `TXPM_INDEX` and `TXPM_INDEX_KEY` or `--index` and `--key`. Nothing is read
before its signature checks out, an expired `meta.json` or a lower serial than the highest seen is refused (the serial is kept in the store's folder), every file is checked against the hash in the signed
record and then the tree hash must be the one recorded before anything enters the store. A dependency with no `from:`/`link:` is looked up as `owner/name` (a bare name is refused: the owner is what keeps one
package from taking another's place); the newest version that fits and is not yanked is taken, or the version the lock names (the lock records the owner), which needs no network when the store has it and is taken
even if yanked. `txpm install owner/name`, `txpm keygen FILE` (secret key, readable by you only; prints the public key) and `txpm publish --to FOLDER --secret-file FILE` (adds the version to an index kept in a folder, a
registry you run yourself) make the whole round trip, tested in `tests/txpm_cli.sh`. `txpm lint` and `txpm publish --owner NAME` run the checks on a package folder; without `--to`, `publish` is a dry run.
The resolver is now async (`await resolve.resolve`) because fetching waits.
`update.texel` is the policy half (`update_test`): `txpm outdated` lists, for each entry of package.yaml that comes from the index, what is newer than the lock by its policy (`pin` says nothing; `notify` lists every newer version and marks a new major;
`follow` lists what `upgrade` would take and says when a newer one is outside the constraint). `txpm upgrade [NAME...]` drops the named entries' packages (any policy; with no names the `follow` ones) from the lock it resolves with, so the newest that fits
is taken, after the usual plan (`-n` stops there). `txpm info owner/name` prints the versions (yanked marked) and the newest one's dependencies and targets, and `txpm search TEXT` matches owner/name and the description in the index's signed `names` file
(one line per package, kept by `add_publish`), which is what makes it work over HTTP, where a folder cannot be listed.
`graph.texel` answers from the lock (`graph_test`): `txpm why NAME` prints every chain from package.yaml down to a package (`client > logger 2.0.0 > fmt 1.2.0`, at most 20, NAME an import name, a package name or `owner/name`) and says when you asked for it yourself;
`txpm world` lists what the project asked for with the locked version and the policy. `prune.texel` takes back store space (`prune_test`): `txpm install` records the project's folder in `<store root>/projects`, and `txpm gc` (alias `clean`; `-n` to look first)
removes the store entries that no recorded project's `package.lock` names, forgetting projects whose folder or lock is gone. A lock that does not parse stops it, so nothing a broken lock needs is lost.
Shortcut in `prune.texel`: no lock between `gc` and an `install` running at the same moment.
`install -g` / `-g` on `remove`, `list`, `world`, `outdated`, `upgrade`: the same commands on **the world**, a project in `<store root>/world` that nobody works in (its entries default to the `follow` policy). `shim.texel` (`shim_test`) writes, for each app or tool
among the world's entries, a launcher in `TXPM_BIN` (or `~/.local/bin`): a short script (`.cmd` on Windows) that sets `TEXEL_DEPS_MAP` to the world's map and runs `texelc run --jit` on the program's main file, so there is nothing to build
and it starts at once. `TXPM_TEXELC` at install time says which `texelc` to use (the default is `texelc` from PATH). Every launcher txpm writes starts with a marker line: a file in `bin` that does not have it is never overwritten, and an install that would
overwrite one is refused before anything is written (`--as` installs under another name); a library (`kind: lib`) is refused too. When an entry leaves the world, its launcher goes (and only launchers of this world). Not built: `deliver = build` (a native
binary) and `deliver = c`, the launchers for Windows are untested here, and warnings in an installed program's source are shown each time it runs (there is no way to hide them yet).
Not built: a hosted registry and uploading to one, advisories, a key-rotation procedure, `install -g` programs, and the lock does not record which index a package came from. Tests: `lock_test`, `resolve_test`, `edit_test` and `manifest_test` in `tests/txpm.sh`, `tests/deps.sh` (the compiler's side: two
versions of one package in one program) and `tests/txpm_cli.sh` (the whole command line, then compiling a program against what it wrote).
Not built: the index, `outdated`/`upgrade` and the policies' effect, `publish`, `audit`, `gc`, programs (`install -g`), `native`, `vendor`.

| What happened | Cost | Status |
|---|---|---|
| The C importer did not read array-typed parameters (`const uint8_t sig[64]`, Monocypher's whole API): "the C type `const uint8_t[64]` is not supported yet". C itself treats such a parameter as a pointer. | A three-line C file with plain pointers. | Fixed: an array parameter is a pointer to its element (`tests/texelc/c_array_params.texel`). A parameter that is an array of arrays (`const int m[][2]`) is still refused, with a clear message. |
| Two imported C files share one translation unit, so a `static` helper of the same name in both is a redefinition (Monocypher's two sources both have `hash_reduce` and `FOR`). | `#define`/`#undef` around the two `#include`s in `vendor/monocypher/monocypher_all.c`. | Open: by design while C sources are `#include`d (it is in `docs/FEATURES.md`). A wrapper over a library with several sources makes one file that includes them. |
| `import c "x.c"` in a module was looked for next to the *main program*, so a module in a folder could not bring its own C file (the Monocypher wrapper needed it). | The path had to be spelled from the program's folder. | Fixed: it is looked for next to the module that says so (`tests/texelc/c_module_relative.texel`). |
| `match` is a statement: `x && (match v \| some(a) => ... \| none => false)` is "expected `\| pattern => ...` arms on the next lines". | A helper function that returns the answer. | By design; the message is clear. |
| The C type for a length is `usize`, not `c.size_t` ("`c.size_t` is not a C type"), and a `str` has no `unwrap`; only `unwrap_or` and `?`. | One search each. | Fine. |
| `std/os` and `std/path` both defined `join_path`, so a module that imported both had to write `path.join_path` everywhere; the friction above, again. | One qualifier per call. | Fixed with it. |
| A `match` arm cannot be a `let`, and `match r \| ok(b) => b \| err(e) => return ...` as a statement is "this value (bool) is not used". | A helper (`_io`) that turns the error and returns the result, called as `let _ = ...?`. | By design. |
| `tests/texelc/tasks.texel` failed about 1 run in 30 on a loaded machine: it assumed a 1 ms sleep outlasts two scheduling rounds. | Found by the suite twice; the test now waits for its workers. | Fixed. |
| `str.ptr` is not NUL-terminated for C: calling `symlink` with it was a type error (`u8*` for `c.char*`) and `c_str(s)` is the way. | One line. | Fine: the type error pointed at the right place. |
