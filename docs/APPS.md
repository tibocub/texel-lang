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
