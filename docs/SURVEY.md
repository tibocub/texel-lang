# What other C-like languages teach us

Why this file exists: texel's syntax and feature set should be close to final before more code is written, so the parser is not rewritten
again and again. This is the first pass. It lists what other languages did, what texel already has, and ends with a checklist of the
decisions to take now.

How far to trust it: what is said about texel was **tested** (December 2026, small programs on the current compiler). What is said about other
languages is **from memory**, not re-read from their documentation; the languages I know less well (V, C3, Hare, Carbon, Jai) are marked.
Check a fact before building on it.

## 1. Three kinds of change, and which ones are urgent

| Kind                 | Examples                                                           | Cost of changing later                                 |
|----------------------|--------------------------------------------------------------------|--------------------------------------------------------|
| **Spelling** (lexer) | comments, string and number syntax, `#{}` interpolation, keywords  | Low: a tool can rewrite old code token by token.       |
| **Shape** (grammar)  | how blocks, declarations, patterns, `match` arms, tags are written | High: every program changes. Needs the migration tool. |
| **Addition**         | a new statement, keyword, type or library function                 | None: old code keeps working.                          |

Only the second kind must be settled now. Additions can wait for a program that needs them, but their shape should be chosen early so they
fit the grammar.

## 2. What texel has and lacks (tested)

| Has                                                                                                                                                                                                                                                                   | Lacks                                                                                                                                                                                                                                                                                |
|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| inclusive range `0..=3`; tuples; nested functions; `0xff`, `0b11`; UFCS; `defer`; named and default arguments; spread; array arithmetic; generics; closures; `gen fn`, `async`, threads, mailboxes; interfaces with defaults; flags; enums with data; `?`, `??`, `?:` | **slices** (`a[1..3]` is "Range is not supported"); digit separators (`1_000_000`); labeled `break`/`continue`; **match guards**; **real or-patterns**; multi-line and raw strings; `assert`; `if let`; optional chaining `?.`; `errdefer`; `select`; one-line blocks; `test` blocks |

**A silent trap found while testing:** `| 1 | 2 => "low"` does not mean "1 or 2". The pattern `1 | 2` is the expression "1 bit-or 2", which is 3. With `n = 3`
the program prints `low`. No error, no warning. Whatever else we choose, this must become either a real feature or an error.

## 3. Language by language

### Zig (a better C, same interop goal)
Borrow:
- `errdefer`: cleanup that runs only if the function returns an error. Less needed in texel (objects close themselves), but useful around `alloc`.
- **Slices** `[]T` (pointer + length): the fix for C's worst habit of passing the two separately.
- Labeled blocks and `break :label value`; `unreachable`; `test "name" { }` blocks next to the code.
- `extern`/`packed` structs for exact C layout (we need them for C interop, see the checklist).
- Principles: no hidden control flow, no hidden allocation, the caller chooses the allocator.
Skip: `comptime` (macros plus `when` cover it, and it is a second language inside the language), no operator overloading (we allow it for your own types).
Also: Zig is useful to us as a **C compiler** (`zig cc`, cross-compiling for tests), not as a target language.

### Odin
Borrow: `distinct` types (a `UserId` that is not an `int`), `or_else`/`or_return` (we already have `??` and `?`), array programming (we have it), `defer`, `bit_set` (we have `flags`).
Skip: `using` (field promotion hides where a name comes from), procedure groups (our decision against overloading stands), `#soa`.
Maybe later: an implicit `context` (allocator, logger) passed to every call.

### D
Borrow: slices `T[]` (the idea Go, Zig and Odin copied), `scope(exit)`/`scope(failure)` (= `defer`/`errdefer`), unit tests next to the code, `@safe`/`@trusted`/`@system`
(we have `unsafe` blocks plus `check --unsafe-report`), UFCS (we have it), `static if` (our `when`), `-betterC` (a subset without the runtime: our `@nogc`).
Skip: compile-time function evaluation, `pure`/`nothrow` annotations, `with`.

### Go
Borrow: one formatter with one style (`gofmt`; we planned that for `texelc fmt`), one tool for build, test, doc (`texel test`, `texel doc`), slices, labeled `break`/`continue`,
`select` for channels (we still lack it), `internal` packages, `go vet`, the race detector (we use ThreadSanitizer).
Skip: structural (implicit) interfaces: ours are explicit (`class C < I`) which keeps dispatch and error messages simple; capitalised names for visibility; `:=`.
Note Go's `case 1, 2:` for "one of several": a good model for our or-patterns (a comma, not a pipe).

### Pony
Idea worth knowing: reference capabilities make data races impossible by types. Too heavy to copy. What we already have is a small version: threads share nothing,
and only "sendable" values are copied in. Pony also marks functions that can fail in their signature (`?`); our `Result` does it in the type.
Skip: capabilities, actors as a keyword (mailboxes are a library).

### Objective-C and Swift
Borrow: `if let` / `guard let` (unwrap and use, one line), optional chaining `a?.b?.c`, protocol default methods (we have), named arguments at calls (we have), `weak` (we have).
Skip: messaging `nil` returns zero (it hides bugs; texel stops with a clear message), selectors and runtime dispatch, `\(x)` interpolation (backslash needs AltGr on French and German keyboards).

### Nim and Crystal (their sources are on this machine)
Already shared: `when`, UFCS, `defer`, macros on the syntax tree, `#{}` interpolation (Crystal's), `unless`.
Borrow: `distinct` types (Nim), `iterator`s (we have `gen fn`).
Skip: `result` implicit variable, union types as nullability (Crystal).

### Rust (as a reference only)
We have `Result`, `?`, `match`, `unsafe`. Missing but cheap: `Option`/`Result` helper functions in the prelude (`map`, `and_then`, `unwrap_or`).
Skip: lifetimes, traits, borrow checking.

### Less well known (less sure of the details)
- **C3** aims to be "C with modern fixes" and stay ABI-compatible: closest in spirit to our C interop goal. Worth reading its contracts-in-comments, slices and `defer`.
- **Hare**: tiny and strict, no hidden allocation, tagged unions, error unions in the type, slices, `defer`.
- **Carbon**: a C++ successor whose point is two-way C++ interop by building on clang: relevant to our C++ plan, read before we write the glue generator.
- **V**, **Jai**: `$if`/`#if` conditional compilation and autofree/context ideas; both are moving targets.

## 4. Syntax freeze checklist

> **Superseded in part:** the final decisions are in `docs/SYNTAX_NEXT.md`. Where that file and this table differ (blocks and `;`, `when` kept as tags, `?.` dropped, `assert`/`test`/`distinct` as library), the file wins.

`keep` means no change proposed. `decided` is already settled with you. `DECIDE` means we need your answer before the parser is touched again.
`add` means an addition: wait, but the shape is suggested.

| #  | Topic                          | Texel today                                                                                                     | Other languages                                                                         | Verdict                                                                                                                                                                                                                      |
|----|--------------------------------|-----------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| 1  | Blocks                         | indentation                                                                                                     | braces (C, Go, Zig, Rust...), `end` (Lua, Ruby)                                         | **decided**: indentation, plus optional `{ }` and `;`                                                                                                                                                                        |
| 2  | Declarations                   | `name: type`                                                                                                    | type first (C, D, Java), `name type` (Go)                                               | **decided**: keep                                                                                                                                                                                                            |
| 3  | Comments                       | `#`, `#[ ]#`                                                                                                    | `//` `/* */`                                                                            | **decided**: keep                                                                                                                                                                                                            |
| 4  | `else if`                      | `else if` works, `elif` is not a word                                                                           | `elif` (Python, Nim), `else if` (C)                                                     | keep `else if`; **later changed on request: `elif` works too and means `else if`**                                                                                                                                           |
| 5  | **Match arms and patterns**    | `\                                                                                                              | pat => expr`, **`\                                                                      | ` inside a pattern is bit-or**                                                                                                                                                                                               | Go/Zig `1, 2`, Rust/OCaml `1 \ | 2`, guards `if` / `where` | **DECIDE**: see section 5 |
| 6  | Compile-time choice            | `@tag` before a declaration                                                                                     | `when`/`version`/`#if`/`cfg` blocks                                                     | **DECIDE**: `when` blocks with `else`                                                                                                                                                                                        |
| 7  | **Slices**                     | none                                                                                                            | `[]T`/`T[]` in Go, D, Zig, Odin, Rust, Hare, C3                                         | **DECIDE**: add `slice[T]` before std grows                                                                                                                                                                                  |
| 8  | String interpolation           | `"#{x}"`                                                                                                        | `${x}`, `{x}`, `\(x)`, `$(x)`                                                           | **decided**: keep `#{x}` (see 5.2)                                                                                                                                                                                           |
| 9  | Multi-line and raw strings     | none                                                                                                            | `"""`, backticks, `r"..."`                                                              | add (spelling only)                                                                                                                                                                                                          |
| 10 | Digit separators               | none                                                                                                            | `1_000_000` (Rust, Zig, D, Odin, Nim, Python)                                           | add (spelling only)                                                                                                                                                                                                          |
| 11 | Ranges                         | `a..b` excludes `b`, `a..=b` includes it                                                                        | Rust the same; Nim `..` includes; Odin `..<`                                            | keep (it works)                                                                                                                                                                                                              |
| 12 | Labeled `break`/`continue`     | none                                                                                                            | Go, Zig, Rust                                                                           | add: `outer: for ...`                                                                                                                                                                                                        |
| 13 | Unwrapping                     | `match`, `?`, `??`                                                                                              | `if let`, `guard`, `?.`                                                                 | add: `if let some(v) = o`, `a?.b`; choose the spelling now                                                                                                                                                                   |
| 14 | Attributes                     | `@export`, `@nogc`                                                                                              | keyword modifiers (`export fn`), `#[...]`, `@(...)`                                     | **DECIDE** with #6 (`@` needs AltGr on AZERTY and QWERTZ)                                                                                                                                                                    |
| 15 | Visibility                     | `_name` is private to its file, **already enforced** for functions, types, constants and variables (not fields) | `pub`, `private`, capital letter                                                        | **decided**: keep; also enforce for fields (docs/SPEC.md §3)                                                                                                                                                                 |
| 16 | Doc comments                   | none                                                                                                            | `///`, `##`, `/** */`                                                                   | proposal: `##`                                                                                                                                                                                                               |
| 17 | Tests and asserts              | `# expect:` lines; no `assert`; `macro test` as an example                                                      | Zig/D `test` blocks, `assert`                                                           | add: `assert`, `test "name"` blocks, `texel test`                                                                                                                                                                            |
| 18 | Cleanup on error               | `defer`                                                                                                         | `errdefer` (Zig), `scope(failure)` (D)                                                  | add `errdefer`                                                                                                                                                                                                               |
| 19 | Distinct types                 | none                                                                                                            | Nim, Odin `distinct`                                                                    | add                                                                                                                                                                                                                          |
| 20 | `select` on channels/mailboxes | none                                                                                                            | Go                                                                                      | add; shape needed for the concurrency story                                                                                                                                                                                  |
| 21 | C layout for interop           | structs by value, imported C structs                                                                            | Zig `extern`/`packed`, C bit-fields and unions                                          | **tested**: `packed` structs import fine; a struct with a **bit-field** or an anonymous **union** member imports with no fields at all (opaque); a union type cannot be declared or read. Importer work, no new texel syntax |
| 22 | `goto`                         | none                                                                                                            | C, Go, D                                                                                | later: only for the C to texel translator, `unsafe` only                                                                                                                                                                     |
| 23 | Generics brackets              | `[T]`                                                                                                           | `<T>` (C++, Rust, Java), `(T)` (Crystal)                                                | keep: `<` is ambiguous in expressions                                                                                                                                                                                        |
| 24 | Lambdas                        | `fn(x) x * x`                                                                                                   | `\                                                                                      | x\                                                                                                                                                                                                                           | x*x`, `x => x*x`               | keep                      |
| 25 | Long lines                     | newlines are ignored inside `( )` and `[ ]`; a line ending in an operator or `,` continues; a deeper `\         | >` line continues; `\` is an error                                                      | `\` at line end (C, Python, shell), `\` in strings (C, Rust)                                                                                                                                                                 | **DECIDE**: section 5.6        |
| 26 | Lists without commas           | commas required (a trailing comma is fine)                                                                      | Lisp, Haskell layout; Go needs commas too                                               | **DECIDE**: only for parameters and named arguments (5.6)                                                                                                                                                                    |
| 27 | Long strings                   | none (`"a" +` on two lines works but joins at run time)                                                         | `"ab" "cd"` (C, Python), `\`-newline (Rust), `"""` blocks (Python, Swift, Kotlin, Java) | **DECIDE** (5.6)                                                                                                                                                                                                             |

## 5. The decisions that need you

**Answers so far (24 December):**
- 5.6: a newline inside a parameter list or named-argument list makes the comma optional; commas stay legal on every line.
- 5.1: **accepted** (optional leading `|`, comma for "one of several", `if` guards, bare `|` in a pattern is an error).
- 5.3: **accepted** (`slice[T]`).
- 5.5: accepted, and found to be built already (see below).
- 5.2: **decided, keep `#{}`.** Shell commands, Makefiles, regexes and prices use `$`, and a single `{x}` (Python, Rust, C#) would clash with code written inside strings, which a language built for meta-programming does all the time. `#` and `{` are on the same modifier key on AZERTY (AltGr) and QWERTY (Shift), so the typing cost is the same as for any brace.
- 5.4 (`when`) waits for a pick. 5.5: field privacy waits for the answer on privacy levels (see 5.8).
- New file `docs/SPEC.md` starts the written specification (names, scope, visibility, closures) and lists three small decisions at its end.

**5.1 Match arms and patterns (row 5).** Today `|` starts an arm and also means bit-or inside a pattern, so `| 1 | 2 =>` silently means 3. My proposal:
- a leading `|` on an arm is optional (vertical `match` keeps it, `texelc fmt` does not touch tokens; a one-line `match { A => 1; B => 2 }` leaves it out);
- "one of several" is a comma, as in Go and Zig: `| 1, 2 => "low"`;
- a guard is `if`: `| x if x > 3 => "big"`;
- a bare `|` inside a pattern is an error that says so.

**5.2 String interpolation (row 8).** `#{x}` needs two AltGr keys on a French keyboard (`#` and `{`), and strings are everywhere. An option that uses only
direct keys on AZERTY and QWERTZ: `$name` for a name and `$(expr)` for an expression (`"sum $(a + b), name $name"`). The cost: `$` already means "splice" inside
macros (`let $name = ...`), though never inside a string. It is a spelling change, so a tool can migrate it. Keep `#{}` if you prefer it.

**5.3 Slices (row 7).** A non-owning view `slice[T]` (pointer and length), made by `a[1..3]`, accepted wherever a read-only sequence is wanted, with `str` as the
text version. It is the one feature almost every C successor has. It must come before more of `std` is written, because functions like `read`, `write` and `sort`
would otherwise be written for `array[T]` and need two versions later.

**5.4 Tags and attributes (rows 6 and 14).** `when` blocks with `else`, plus a signature check across the variants. Attributes: keep `@` or use keyword modifiers.

**5.5 Visibility (row 15).** Correction: this already works. A leading `_` makes a function, type, constant or variable private to its file and a use from outside is a compile error. Only **fields** are not covered (`p._secret` works from another module); closing that gap is the remaining work.

**5.6 Long lines, lists and strings (rows 25 to 27).** Tested today: a multi-line parameter list or call works **with commas** (a trailing comma too, `)` on its own line, then the
indented body); without commas it is an error; `1 +` at the end of a line continues, `+ 2` at the start of the next does not (only operators with no unary form, like `&&`, `==`, `|>`,
continue from the start of a line); a `\` outside a string is "unexpected character"; two adjacent string literals are an error. My proposal:
- Parameters and named arguments may be separated by a newline instead of a comma. This is safe because the next item always starts with `name:`, which is only two tokens of lookahead.
  Positional arguments and array elements keep their commas: `[1` newline `-2]` could be one element or two (the reason Go requires trailing commas). Commas stay legal everywhere.
- No `\` line continuation in code for now. The rules above cover most cases (break after an operator, a comma or an open bracket), `\` needs AltGr on AZERTY and QWERTZ, and
  a space after it silently breaks the line (a classic C and Python trap). If we ever add it, a `\` followed by spaces and a newline must be an error.
- Strings: a `\` at the end of a line **inside a string** skips the newline and the next line's indentation (Rust's rule; `\` is already the escape character, so no new key), plus
  `"""` blocks for multi-line text with the indentation of the closing quotes removed. No adjacent-literal joining: in a list, `["apple" "pear"]` with a forgotten comma would silently become one string.
- `"a" + "b"` of two constants should be joined by the compiler instead of at run time.

**5.7 Research for 5.2, 5.4 and 5.5 (24 December; other languages from memory, texel numbers measured on 414 files).**

*Interpolation.* Measured: 6,787 string literals, 1,304 interpolate (19%), 2,037 interpolations. Their shape: bare name 31%, `a.b.c` 24%, with a call 29%, other expression 15%.
Characters that occur literally inside strings: `$` 12, `{` 73, `%` 60, `&` 50, `@` 19, `^` 17, `~` 14. So `$` is the rarest of the candidates, and a bare `{` (Python, Rust, C#)
would clash six times more often. Others: Ruby/Crystal/Elixir `#{}`; JavaScript `${}`; Kotlin and Dart `$name` and `${}`; Scala `$name` with `$$` for a literal dollar; Swift `\()`; Python/C# `{}` with `{{`
doubling and a prefix (`f"..."`, `$"..."`); Rust `{}` with `{{`; Go, Zig, Odin: none, printf-style `%`. Texel's `$$` idea is exactly Scala's, and `%%` in printf.
Proposal: `$name` for a bare name, `$(expr)` for anything else, `$$` for a dollar sign, and a **strict** rule: any other `$` in a string is an error ("write `$$` for a dollar sign"),
so a price or a shell variable is never silently turned into a value or silently kept. Costs: `$name_x` reads as one name (write `$(name)_x`); a macro that splices into an interpolation reads
`"$($n)"` (one occurrence today); 12 strings need `$$` (the migration tool does it); the `\#` escape (3 uses) disappears. `%` is a bad choice because strings handed to C `printf` contain it.

*Conditional compilation.* C, C++, C#: `#if` text preprocessor. Rust: `#[cfg(...)]` on an item or statement. Go: a build line at the top of a file, or a file name ending in `_windows.go`. D: `version(...)` and `static if`.
Nim and Odin: `when cond:` ... `else:`. Swift: `#if os(Windows)` ... `#else`. V: `$if windows {`. Zig: a plain `if` whose condition is known at compile time (the untaken branch is not analysed). Kotlin: `expect`/`actual` declarations.
Smallest for texel: Zig's way (no new word: an `if` whose condition uses only build tags is decided while compiling); next smallest: `when`, one keyword that replaces `@posix`, `@windows`, `@all(...)`, `@any(...)`.

*Field privacy.* Camps: no enforcement, a convention (Python, JavaScript, Zig, Odin, Lua); private to the module or package (Go, D, Nim, Rust); private to the class (Java, C#, C++, Swift). No camp treats functions and fields differently.
Texel today is in an odd middle: functions, types, constants and variables with `_` are private to their file, fields are not. Six fields start with `_` in our code, all tuple fields `_0` to `_4` in the prelude, which must stay public (`t._0`).

**5.8 Privacy levels.** Measured on `std/` and `selfhost/` (50 files, 1,068 top-level names): 77 names (7%) are private with `_`, in 6 files; **no class inherits from a class or interface in another file** (0 cases, 0 in the same file either).
Languages with several levels: Java (4), Kotlin (4), C# (6), Swift (6), Rust (`pub(self)`, `pub(super)`, `pub(crate)`, `pub(in path)`), D (4), Scala (`private[x]`); with two: Go, Zig, Nim, Odin.
Levels that earn their place: public, file-private, and (once libraries exist) library-internal (`internal` in Kotlin, Swift and C#; `pub(crate)` in Rust; `internal/` in Go). `protected` matters when subclasses live in other files (GUI and game frameworks), which our code never does.
Proposal: two levels now (public, and `_name` for file-private, enforced for fields too). Add levels later as **attributes** (`@internal`, `@protected`), since the attribute syntax exists (`@export`, `@nogc`) and adding one is an addition, not a grammar change.

## 6. What we would add anyway (no decision needed)
`assert`, `test` blocks with `texel test`, `errdefer`, `distinct`, labeled `break`, `if let`, `?.`, digit separators, multi-line and raw strings, `Option` and
`Result` helpers. Each is small and old programs keep working.

## 7. Not checked yet
- Unions, bit-fields and `packed` structs in C import (row 21).
- Whether `$` in interpolation clashes with anything in the lexer besides macros.
- The less well known languages (V, C3, Hare, Carbon, Jai) were not looked at in detail.
- What Go's and Zig's newest versions changed.
