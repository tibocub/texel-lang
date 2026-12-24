> **History.** The Nim compiler this plan ports was deleted on 2026-12-24 (see `docs/NIM_RETIREMENT.md`); the `compiler/*.nim`, `tests/*.nim` and `*_same` names below are at the git tag `nim-last`.

# Self-hosting: what is missing

Goal: the compiler and the interpreter written in texel, built once by the Nim bootstrap compiler, then rebuilt by
themselves (stage 2 and stage 3 must emit identical C). The Nim compiler is about 9,500 lines (`check.nim` 3,163,
`vm.nim` 1,500, `backend_c.nim` 880, `parser.nim` 770). Status of each requirement is tracked here; update it as
things land. Probed on 2026-12-21 against the compiler at commit `769672b`.

## Language gaps

| #  | Gap                                                                              | Probe result                                             | Status                                                                                                                                                                 |
|----|----------------------------------------------------------------------------------|----------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| L1 | Tuples and destructuring (`fn f(): (int, int)`, `let (a, b) = f()`)              | syntax error                                             | **done**: `(a, b)`, `(A, B)`, `let (a, b) = t`, `t.0`; generic structs `Tuple2`..`Tuple6` in the prelude                                                               |
| L2 | Default parameter values (`fn f(a: int, b: int = 5)`)                            | "not supported by the compiler yet"                      | **done** (not in generic functions or `var`/`ref` parameters)                                                                                                          |
| L3 | Mutable top-level variables                                                      | "only functions, structs and C imports at the top level" | **done**: `var x = 0` / `var x: T = ...`, set by `__init_globals` before `main`, released after it                                                                     |
| L4 | Nested functions                                                                 | "only allowed at the top level"                          | **done**: lifted to `outer__inner`; they cannot use the outer function's variables (use a closure for that)                                                            |
| L5 | Per-module namespaces (all names share one space; `_` makes a name file-private) | two modules cannot define one public name                | **done**: a name two modules define is renamed `module__name` in each; `m.name` picks one; the plain name is an error when two imported modules define it              |
| L6 | Ordering on `str` (`<`, `>`)                                                     | "cannot be applied to str"                               | **done**: `<` `<=` `>` `>=` compare bytes (like `strcmp`), through the `str_cmp` builtin                                                                               |
| L7 | Methods on `str` (`s.len`, `s.slice`)                                            | "a str has no methods"                                   | **done** as functions callable with method syntax: `import std/str`, then `s.split(",")`, `s.starts_with(p)`, `s.trim()`; builtins `str_slice` and (unsafe) `str_from` |

Works already: `for x in array`, `match` on strings, C file I/O through `import c "stdio.h"`, closures, generics,
enums with payloads, classes with inheritance, interfaces, `Result`/`Option` with `?`.

## Standard library gaps (`std/`)

- strings: split, find, replace, trim, starts/ends-with, substring, join (exists), repeat, case, int and float parsing
  and formatting, a string builder
- files and system: read and write a file, list a directory, file exists, run a process and capture its output,
  environment variables, current directory, path join/split
- collections: sorting, a set type, `array` insert/remove/slice/reverse/contains/index_of
- characters: classification (digit, letter, space) and conversion

## Compiler-specific work

- **Embedded files.** Done: the `embed("path")` builtin (a compile-time file include) puts `runtime/rt.h` and `std/*.texel` into the binary.
- **libclang.** `cimport.nim` (419 lines) moves to texel code calling libclang through the C interop.
- **Errors.** `check.nim` reports errors by raising a Nim exception. In texel that becomes `Result` and `?`, or an
  abort carrying a diagnostic.
- **Bootstrap protocol.** `make bootstrap`: Nim builds stage 1 (texel compiler in texel), stage 1 builds stage 2, stage 2
  builds stage 3; the generated C of stages 2 and 3 must be identical. Ship the generated C of a known-good stage so
  users need only a C compiler.
- **The interpreter** (`vm.nim`) also moves, but it can come after the compiler: the compiler can emit C for it.

## Order

1. L1 to L5, one at a time, each with tests on every backend.
2. **Done:** `std/str` (find, split, replace, trim, case, parse_int, `StringBuilder`), `std/os` (files, `run`, `capture`, `getenv`, paths), and in the prelude `sort`, `sort_by`, `index_of`, `has`, `reverse`, `sub`, `insert_at`, `remove_at`, `Set`. Shortcuts: `capture` goes through a temp file (no `popen` in C11); parse of floats missing. Files and directories now have the proper API in `std/fs` + `std/path` (texelc only, like `std/thread`); the compiler can move to it and `std/os`'s file functions can go.
3. **Done:** `selfhost/diag.texel` and `selfhost/lexer.texel` (errors are `Result` values). `tests/lexer_same.sh` compiles `selfhost/tokens.texel` and compares its token dump with `texel tokens FILE` (the Nim lexer) on every `.texel` file of the repository plus 11 error samples (`tests/lexer_errors/`): 296 files, 0 differ; also checked under the interpreter. Found on the way: a header spanning several lines could not be followed by a block (parser fixed); a plain enum can be cast to its number with `as`; `texel run FILE args...` passes arguments to the program; defaults of a generic class can name its type parameters.
4. `ast.nim` and `parser.nim` **done** (`selfhost/ast.texel`, `selfhost/parser.texel`); `tests/parser_same.sh` compares the full tree (kinds, text, spans, flags, type parameters) and the errors with the Nim parser on 326 files, including 24 syntax-error samples (`tests/parser_errors/`): 0 differ. `printer.nim` **done** too (`selfhost/printer.texel`, `tests/printer_same.sh`: identical output on 292 files).
5. **Done:** `ir`, `check`, `backend_c` (with `--lib` headers), `modules`, `macros`, `cimport`, the `texelc` driver. **Done too:** `layout` (`selfhost/layout.texel`, `texelc layout-check`, `tests/layout.sh`: the asserts compile against `rt.h` on every program; they were byte-identical to the Nim compiler's until the object header grew to 24 bytes on 2026-12-23, so the Nim layout is no longer the reference). **Done too:** the interpreter core (`selfhost/vm.texel` + `selfhost/ffi_shim.h`: `texelc run --interp`; 137 corpus programs give the same output and exit status as the Nim interpreter, and it runs `fib(25)` about 3 times faster than the Nim one, being compiled C). **Done too:** `tccjit` (`selfhost/tcc.texel` + `tcc_shim.h`: `texelc run --jit`, and `import c "x.c"` under `--interp`) and `repl` (`selfhost/repl.texel`: `texelc repl`; `tests/repl_same.sh` feeds the same 6 sessions to both REPLs and requires identical output). **Done too:** the debugger (`selfhost/dbg.texel` + the hooks in `vm.texel`: `texelc dbg FILE`, and the REPL's `:break`/`:breaks`/`:delete`/`:debug`; `tests/debug_same.sh` pipes 8 command scripts into both debuggers and requires identical output). **Done too:** `rt.h` and `std/` are part of the `texelc` binary: the new `embed("path")` builtin (both checkers, `tests/programs/embed.texel`) reads a file when compiling and keeps it as a string literal, so `texelc` runs from any folder (`TEXEL_STD` / `TEXEL_RUNTIME` still name a folder to read instead). **Done too:** host tags from the C compiler's own macros (`host_shim.h`) and from `--cc` (mingw, emcc, android), mingw header flags for libclang, `--runner`, `.exe`/`.dll` naming, `texelc same`, `texelc debug` (gdb), and lazy libclang. `tests/programs.nim` has "texelc:" configurations (gcc with sanitizers; with `TEXEL_WINDOWS=1` also mingw under wine). **Left:** nothing in the compiler itself.
6. **Done:** the bootstrap loop (`tests/bootstrap.sh`), and the seed: `bootstrap/texelc.c` is the compiler's own C (about 67,000 lines), so `make` builds `build/texelc` with a C compiler, libffi and the clang-c headers, and no Nim (about 10 s at `-O0`). `tests/seed.sh` builds the seed with plain `cc` and requires that the compiler it makes reaches the same fixpoint as the current sources. `make seed` (`tools/update-seed.sh`) writes a new seed; it is needed only when `selfhost/` starts using a language feature the old seed lacks, and the test says so.

## Style of the texel code in this repository
A function ends with an explicit `return x` (the language also allows a bare tail value, but `return` reads better).
`selfhost/`, `std/` and the new test programs follow this; the examples in `docs/examples/` may still show the tail form.

## Progress on step 5 (ir, layout, check, backend_c, ...)
- `selfhost/ir.texel`: the whole IR (types, builders, `dump`) is ported; `std/fmt.texel` gives it Nim's float spelling.
  Checked by a smoke test only: its real comparison (`texel ir` against the texel checker's dump) needs the checker.
- Found while porting and fixed in the compiler: the C constructor of a class used `loc` and `o` as its own parameter and
  local names, which broke a class with fields of those names; a function's last line may now be `return`
  without dead cleanup after it; named arguments `f(a, b: 2)` work for functions and methods (the checker's code relies on them).
- Next: `layout.nim` (small), then `check.nim` (3,345 lines). Plan for the checker: port it in the order of its sections
  (types and scopes, expressions, calls, statements, classes/interfaces/enums, generics, closures, modules), and
  compare `texel ir` with the texel checker's `dump` on the whole corpus after each section.

### Checker, layer 1 (done)
`selfhost/check.texel` lowers programs made of top-level functions over integers, floats and bool: locals, assignment (all
compound forms), `if`/`else`, ternary, `while`, `for a..b`, `break`/`continue`/`return`, `&&`/`||`, casts, calls with
default and named arguments, `print` with `#{}`. Everything else says "is not supported by the compiler yet".
`tests/check_same.sh` runs it on the whole corpus and compares each accepted program's IR with `texel ir` (the prelude's
own functions that `texel ir` also lists are ignored): 28 programs equal, 0 differ. What blocks the other 116, by count:
classes 23, structs 17, `import` 13, C imports 10, other types 6, macros 4, arrays 4, `unsafe` 3, interfaces 3, enums 3.
Next layers: `str` and arrays (this needs the ownership machinery, `frames`), structs, classes, enums and `match`, generics,
modules and the prelude, closures, then the C-import and macro paths.

Found while doing it: `array[T]` and `array[T?]` got one C name but two generated copies (a redefinition error in C):
fixed in `backend_c.nim`, test `array_nullable_elem`. `std/fmt.float_repr` now follows Nim's float spelling exactly.

### Checker, layer 2 (done): ownership and `str`
Added to `selfhost/check.texel`: the reference-counting frames (`track`, `own`, `hoist_owned`, `settle`, `stable_arg`,
`emit_return`, scope-end releases, `break`/`continue` releases), `str` as a type for locals, parameters, results and branches,
`+ == != < <= > >=` on strings, `s.len`, `s[i]`, `"#{..}"` as a value, and character literals. The new test program
`strings_ownership` exercises these and its IR equals the Nim checker's (32 programs equal, 0 differ).

### Checker, layer 3 (done): structs and methods
Struct declarations (fields, defaults, dependency order), struct literals (named fields, defaults, `...` spread), field
access and assignment (with the mutability rules), methods including `var self`, `x.f()` as `f(x)` (UFCS), named and default
arguments on methods. `structs_checker` exercises them: 37 programs equal, 0 differ.
Texel limits met while writing it (all fixed afterwards, see layer 5 notes): `Map[str, array[T?]]` written as a type in an
expression, array `const`s, and `for ch in text`.

### Checker, layer 4 (done): arrays
`array[T]` types, literals, `.len`, `a[i]` (read and write, also `+=`), `push`, `pop`, `for x in xs` / `for i, x in xs`, and
printing an array (the generated `tx_wr_*` helper functions come last in the program, as in check.nim). Not yet: spread
in literals (needs the prelude's `extend`), array arithmetic and `==` (needs `zip_with`, `map`, `array_eq`), `.ptr`.
`arrays_checker` exercises them: 40 programs equal, 0 differ.

### Checker, layer 5 (done): classes
Class declarations (fields, defaults, `T?` nullable types), `Class.new(...)`, `NULL`, conditions on nullable classes,
`==`/`!=` on classes (a `T` meeting a `T?` is widened), ternary joining `T` and `T?`, `x as T` / `x as T?`, method calls
(null-checked receiver, held for the call), `drop`. 52 programs equal, 0 differ. Not yet: inheritance, interfaces,
`super`, `is`, downcasts, `weak[T]`, `own[T]`, generics.
Bugs found by the port and fixed in both checkers: `cond` now evaluates a value that depends on counted temporaries into a
temporary (the texel version had lost this step); a local that reuses a parameter's name (`var a = a + 1`) produced C that
did not compile, it is now the error "is already declared in this scope" (test `error_shadow_param`).

### Compiler gaps closed (found by the port)
- `Map[str, array[Node?]].new()`: a `T?` inside a generic written in an expression is now read as a type.
- `const NAMES = ["a", "b"]`: a top-level constant may be an array of literals (a fresh array at each use).
- `for ch in text` / `for i, ch in text` walks the bytes as `uint8_t` (and `size_t` positions). Tests `nim_gaps`, `for_str`.

### Checker, layer 6 (done): enums and `match`
Plain and payload enums (declaration order independent, dependency-ordered), `Enum.Variant`, `Enum.Variant(args)` with named
and `void` fields, enum to int casts, `==` on plain enums, `match` as expression and statement (variant arms with bindings,
`_`, literal arms, exhaustiveness errors). `enums_checker` exercises it: 55 programs equal, 0 differ. Not yet: `flags`
enums, generic enums (`Result`, `Option`: next, with generics), guards.

### Checker, layer 7a (done): user generics
Generic structs, classes and enums (`Pair[A, B]`, `Box[T]`, `Opt[T]`), instantiated per set of type arguments and mangled
the same way as `check.nim`; generic functions with inference from arguments and the expected result
(`first[T](a: array[T])`); `Opt.Some(3)`, `Opt[int].Nothing()`, `Pair[int, str](...)`, `Box[double].new(...)`.
`generics_checker` and `generic_fns` match: 58 programs equal, 0 differ. Not yet: function arguments to generic functions
(closures), `Result`/`Option` and `?`/`??` (they come with the prelude), generic interfaces.

### Module loader and the prelude (done): `selfhost/modules.texel`
A port of `compiler/modules.nim`: `import a/b` and `import std/x`, `as` aliases, `alias.name` rewriting, renames when two
modules define one name, `_private` names, tag filtering (`@linux`, `@!windows`, `@any(..)`, typo detection), and the implicit
prelude (a declaration of your own replaces the prelude's). `tests/modules_same.sh` compares the merged declarations with
`texel expand` on 286 programs: 0 differ. `std/x` is embedded in the binary (`$TEXEL_STD` reads a folder instead); the host tags are fixed to Linux x86_64 (`--tag` adds more).
The checker now gets the merged tree, so the prelude is in scope: `ok/err/some/none`, `?`, `??`/`?:`, and the builtins
`arg_count`, `arg`, `str_slice`, `hash`, `panic`. 61 programs equal, 0 differ.
What blocks most of the rest: C imports and `unsafe` (31 + 8 programs: `std/str`, `std/os` and the C tests), then
`Annotated` (`@export`, `@nogc`), closures and `|>`, top-level `const`/`var`, interfaces and inheritance, macros.

### Checker: top-level `const` and `var` (done)
`const` (a number, bool, string or array of literals, written out at each use) and `var` (static storage; `__init_globals`
runs before `main`, counted globals are released after it). `globals_checker`: 64 programs equal, 0 differ.

### Checker: `unsafe` and raw pointers (done)
`unsafe` blocks, `T*` types, `&x`, `*p`, `p[i]`, `p->f`, assignment through them, pointer casts, `NULL` for pointers,
`==`/`!=` and conditions on pointers, `T*` to `void*`, `alloc`, `free`, `sizeof`, `str_from`, `arena.alloc(T, n)`, `a.ptr`.
`std/str` and `selfhost/ast.texel` now check completely. 78 programs equal, 0 differ.

### Checker: tuples (done)
`(a, b)` values (the prelude's `TupleN` structs), `let (x, y) = pair`, `t.0`. With this, `selfhost/ast`, `diag`, `lexer`,
`parser`, `printer` and `tokens_fmt` check completely and match the Nim IR. 84 programs equal, 0 differ.
Every other self-hosted file is now blocked only by C imports (`std/os`, `std/fmt`, `std/math`, `std/build`).

## C imports, maps, void arms, and the C backend (checker layers 8-10)

- **`selfhost/cimport.texel`** is `compiler/cimport.nim` over libclang. texel calls libclang through `import c "clang_shim.h" as cl`;
  the shim (`selfhost/clang_shim.h`) only adds three inline accessors for `CXType`/`CXToken`, which hold C arrays and so are opaque to texel.
  libclang is loaded with `dlopen` when the first header is imported (`clang_shim.h`'s `tx_` wrappers), so `texelc` is not linked against it; errors are `Result[.., str]`.
- **Checker:** `import c` declarations, `ns.NAME` constants/variables, C calls (variadic, `pspell` casts, C structs, fn-pointer arguments),
  `c.*` and `ns.Type` types, `fnptr(...)` types and calls through them, `c_str`, `c"..."`, and function names as values.
  Maps: `for k, v in m`, `m[k]`, `m[k] = v`. UFCS also reaches generic functions (`xs.has(x)`, `xs.insert_at(i, x)`).
- **`selfhost/backend_c.texel`** is `compiler/backend_c.nim`; `tests/backend_same.sh` requires byte-identical C on every program the
  texel front end accepts (111 of 164 at the time of writing). shortcut: the `--layout` static asserts are not ported (`--lib` headers are: `emit_header`).
- Bugs the port found in the Nim compiler, both fixed with regression tests (`unsafe_call_temps`, `void_arm_calls`): the counted
  temporaries of a block's last call were released *before* the call, and the last call of a `match` arm or `if/else` branch was
  dropped when it returned nothing.
- The texel checker now handles every language feature the Nim one does, except `lift` of values other than str/bool/numbers/Ast (same as
  Nim) and the compile-time program machinery in `check_module` itself: attributes, `own`/`weak`/`box`, inheritance and interfaces, `is`
  and downcasts, operator functions, `flags`, nested functions, closures, array spread and operators, map literals, `lift`.
  `tests/check_same.py` / `tests/backend_same.py` compare 163 / 164 programs with 0 differences; the 4 programs they skip are the macro
  programs, because `checkdump` and `ccdump` do not expand macros (macros are compared by `tests/macros_same.sh` instead).

## Bootstrap (tests/bootstrap.sh)

`selfhost/texelc.texel` is the compiler driver in texel (`texelc ir|emit-c|build|run FILE`, with `-o -l -L -I -D --cc -O --sanitize --werror
--keep-c --no-line`). The loop that proves it self-hosts:

1. stage 1: the Nim compiler builds `texelc` (`-l ffi`);
2. stage 2: stage 1 compiles `selfhost/texelc.texel` and the C compiler turns the result into a program;
3. stage 3: stage 2 compiles `selfhost/texelc.texel` again.

The C of stages 1 and 2 must be identical, and equal to what the Nim compiler writes for the same source (50,740 lines, about 80 s with
the C compile). The driver embeds `runtime/rt.h`
and `std/` (`$TEXEL_RUNTIME` and `$TEXEL_STD` name a folder to read instead), reads its host tags from the C compiler's macros, and knows mingw targets. `--lib` works: `texelc build --lib FILE` writes `libNAME.so` and `NAME.h`, and `tests/export.sh` checks that its header equals the Nim compiler's and that Python can call the library.
Macros work in `texelc` (`selfhost/macros.texel`, a port of `compiler/macros.nim`): the compile-time program is built by the texel compiler
and run as a compiled program, as the Nim compiler's default path does. `tests/macros_same.sh` runs all 7 macro programs through both
compilers and requires the same output and exit status. shortcut: the macro driver goes through `mktemp -d` and `rm -rf` (Linux/macOS).

## What is left (the state after the seed)
Everything the Nim `texel` does is done by `texelc`, in texel, and checked against the Nim version on the whole corpus: `tests/check_same.sh`,
`backend_same.sh`, `macros_same.sh`, `repl_same.sh`, `debug_same.sh`, `export.sh`, `bootstrap.sh`, `seed.sh`, and the program matrix
(`tests/programs.nim`) with the texel interpreter, the texel JIT and texelc-driven C builds (gcc, and mingw under wine). The compiler builds without Nim
from `bootstrap/texelc.c`. What remains is a decision, not work: the Nim compiler (`compiler/`) is now the frozen bootstrap. Keeping it gives a second
implementation to compare against (every `*_same` test), and it must still build the seed's successor, so it stays until the comparisons are no longer
wanted. Known limits of the texel version: shortcuts of `selfhost/vm.texel` (an abort unwinds with `setjmp`/`longjmp` through `ffi_shim.h`'s `tx_catch`,
used by the REPL and the macro runner, and exits at once otherwise; a macro run nested inside a debugged program would reset its session, which the Nim
one saves and restores; libffi's structs are hidden behind `ffi_shim.h`), and of `selfhost/tcc.texel` (a C file that changed is not compiled again).
Not checked: macOS, BSD, Android and iOS hosts, and a Windows host (only the mingw cross build is run, under wine).
