# What texel does that C does not

Every feature that is not plain C, what it does, and what C code it stands for. The compiler
writes C, so each one has a C meaning; `texelc emit-c FILE` shows it. Syntax marked PROVISIONAL is
the compiler author's guess, not a decision (see `DESIGN.md`).

## Values and types

Three rings of types, from everyday to raw:
1. **Everyday code:** `int` (pointer-sized, `ptrdiff_t`; lengths are `int`), the fixed-size integers `i8 i16 i32 i64 u8 u16 u32 u64`, `usize`, the floats `f32 f64`, `bool`, `char`, `rune`, `str`, `array`,
   structs, classes. Same size and same behaviour on every target; each is one C type (or a plain C struct). The short names are the stdint and C names under another
   spelling, the same types (`u8` is `uint8_t`, `usize` is `size_t`, `f64` is `double`), so both spellings mix freely and `emit-c` writes the C names. There are
   no other widths (no `i7`, no `u128`): the types are the ones C has everywhere. Literals take the type name as a suffix: `255u8`, `5i64`, `1.5f32`, `3usize`
   (C's `u`, `ll`, `ull` and `f` still work). `isize` (`ptrdiff_t`) is a signed type as wide as a pointer, its own type like `usize`: mixing it with `i64` needs `as`.
   `T.max` and `T.min` are the limits of an integer type as constants of that type (`u64.max`, `i32.min`, `int.max`; a variable named `i32` takes the name back).
   `noreturn` is only a function's result type: `fn die(msg: str): noreturn` must end every path in `panic(...)` or another `noreturn` call (checked), may not
   `return`, and the C output marks it `_Noreturn`. A call to one counts as the end of a function that has to return a value. The check finds such functions by plain
   name, so a local function with the same name as a `noreturn` one could be mistaken for it.
2. **Raw control:** `T*`, `alloc`/`free`, `unsafe`, `c.void*`, casts, `fnptr`, `+%`: C's machine model, for when you want to tune.
3. **C's platform-dependent types:** `c.long`, `c.ulong`, `c.longlong`, `c.ulonglong`, `c.char`, `c.wchar_t`. They differ between targets (`long` is 32 bits on
   Windows and 64 on Linux, `int64_t` is `long` on Linux and `long long` on Windows and macOS, `char` is signed on x86 and unsigned on ARM Linux), so they
   are never the same type as a fixed-width one: a type error is the same on every target. They come from C headers and type inference carries them;
   you rarely write the name. Turning one into an everyday type is one `as`, the place where a platform difference can enter.
   `c.int`, `c.uint`, `c.short` and `c.ushort` are not in this ring: they are `int32_t`, `uint32_t`, `int16_t` and `uint16_t` on every target we build
   for (the runtime asserts it), so they mix freely.

| texel                          | What it is                                                                                                                                                                                                                             | In C terms                                                                                                                                                                |
|--------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `int`, `u8`, `f64`, `usize`... | `int` is `ptrdiff_t` (64-bit on desktops, 32-bit on wasm and microcontrollers), C's `int` is `c.int`; `u8` = `uint8_t`, `f64` = `double`, `usize` = `size_t`; both spellings work                                                      | the same types; `c.int`, `c.long`, `c.char` name C's platform-dependent ones                                                                                              |
| `x.len`                        | the size of a `str`, array or `Map`, and of any type with a `fn len(self)`, which is read without parentheses                                                                                                                          | `strlen(s)`, or a count kept by hand                                                                                                                                      |
| `char`, `rune`                 | `char`: an unsigned byte that prints as a character (`'a'`); `rune`: a 32-bit code point that prints as UTF-8 (`U'é'`). In C: `uint8_t`, `uint32_t`                                                                                    |
| `str`                          | immutable bytes plus length, UTF-8, counted when it owns a buffer                                                                                                                                                                      | `struct { const char *p; size_t n; obj *own; }` (always NUL-terminated, so `c_str(s)` is free)                                                                            |
| `array[T]`                     | growable array, a shared reference like a class                                                                                                                                                                                        | a counted struct `{ len, cap, T *data }` generated per element type                                                                                                       |
| `slice[T]`                     | a view of part of an array: `a[i..j]`, `a[i..]`, `a[..j]`, `a[..]` (a struct of the array, an offset and a length, written in texel in `std/prelude.texel`)                                                                            |
| `Map[K, V]`                    | insertion-ordered hash map (written in texel, `std/prelude.texel`)                                                                                                                                                                     | no equivalent; ~100 lines of C if hand-written                                                                                                                            |
| `struct`                       | value type, copied on assignment                                                                                                                                                                                                       | a C struct                                                                                                                                                                |
| `class`                        | shared object, freed when its last reference goes                                                                                                                                                                                      | a heap struct with a reference count in its header                                                                                                                        |
| `T?`                           | a class reference that may be `NULL` (`T` never is)                                                                                                                                                                                    | a pointer plus a null check at use                                                                                                                                        |
| `class B < A`                  | single inheritance with overriding; calls through the base type pick the version of the real class                                                                                                                                     | `struct s_B { s_A tx_base; ... }`; a call tests the object's type when something overrides it (a `switch` above 64 classes)                                               |
| `interface J < I`              | an interface extending others: a class implementing `J` provides the methods of `J` and `I`; a `J` value has them all and converts to `I`                                                                                              | the same function-pointer table idea, with the parent's methods in it                                                                                                     |
| `ref p: T`                     | a parameter that is lent read-only, with no copy (`ref` only before a parameter name)                                                                                                                                                  | `const T *p`, with the `&` and `*` written for you                                                                                                                        |
| `interface I`                  | a list of method signatures, some with a body as a default (a class gets it unless it defines its own); a class lists it after `<` (`class C < Base, I`) and must have every method; a value of type `I` calls the class's own version | a function-pointer table, here a chain of tests on the object's type, or a `switch` on its class number above 64 classes (the program is closed, so every class is known) |
| `flags Perm` (names below)     | a set of named bits: `Perm.Read \                                                                                                                                                                                                      | Perm.Write`, `&`, `^`, `~`, `has(f)`, `any(f)`, `is_empty()`, `names()`; each name is a different bit, at most 32                                                         | a `uint32_t` of `#define`d bits, with the masking written for you (it is a struct of one `uint32_t`) |
| `x is T`                       | is the object a `T` (or something derived from / conforming to `T`)? false for `NULL`                                                                                                                                                  | compare the object's type tag                                                                                                                                             |
| `x as T`, `x as T?`            | downcast: `T` aborts if the object is not a `T`; `T?` gives `NULL` instead                                                                                                                                                             | a checked cast                                                                                                                                                            |
| `weak[T]`                      | reference that does not keep the object alive; `get()` gives `T?`                                                                                                                                                                      | a pointer and a second counter; see `CYCLES.md`                                                                                                                           |
| `enum` with data               | tagged union, checked `match`                                                                                                                                                                                                          | `struct { int tag; union {...} }`                                                                                                                                         |
| `T*`                           | raw pointer, only inside `unsafe`                                                                                                                                                                                                      | the same                                                                                                                                                                  |
| `fn(A): R`                     | closure: code plus the variables it captured (copies)                                                                                                                                                                                  | a counted struct `{ fn pointer, captured values }` called as `f->fn(f, args)`                                                                                             |
| `fnptr(A): R`                  | a plain C function pointer, nothing captured                                                                                                                                                                                           | `R (*)(A)`                                                                                                                                                                |
| `type Name = T`                | another name for a type, as C's `typedef`: the same type, so `Meters` and `f64` mix freely; top level only, no type parameters                                                                                                         |
| `type Name = distinct T`       | a new number type that does not mix with `T` or other types                                                                                                                                                                            |
| generics `[T]`                 | one copy of the code per concrete type                                                                                                                                                                                                 | what C macros or templates would produce                                                                                                                                  |

`Map` hashes are keyed by a number picked once per run, so that whoever supplies the keys cannot choose colliding ones (which would
make a map crawl). So `hash(x)` gives a different value in each run: do not store it; for that use `std/xxhash` or `std/sha256`. Iteration
order is the order of insertion, as before.

### Slices

- `a[i..j]` (also `a[i..=j]`, `a[i..]`, `a[..j]`, `a[..]`) is a `slice[T]`: **a view of the same elements, not a copy**. It holds the array, so the array stays alive as long as
  any slice of it does. `s[i]` reads and writes the array's element (`s[i] = v`, `s[i] += 1`, `s[i].x = 1` and `&s[i]` all work), `s.len` is its length, `for x in s` and
  `for i, x in s` walk it, and `s[lo..hi]` makes a smaller view. A slice is a struct: copying it copies the view, not the elements.
- Indexes are checked against **the slice's own length**, not the array's (`s[2]` on a 2-element slice aborts even if the array is longer), and so are `lo` and `hi`
  (`0 <= lo <= hi <= len`). A bad range stops at the line of the range with its numbers (`slice range 2..4 out of bounds (length 3)`, from the compiler's own check, which also
  evaluates `lo` and `hi` once, left to right); a bad index stops at the line of the index with the array's message (`index out of bounds`). A slice does not keep the array's length:
  if the array shrank under it, a read past the array's end stops there too.
- `print("#{s}")` writes `[2, 3]` like an array; `s == t` and `s != t` compare the elements (two slices of the same type); `s.to_array()` is a copy of the elements as an array of their own.
- An array does **not** convert to a slice by itself: pass `a[..]`. Spelling `slice[T]` in a signature infers `T` for a generic function like `array[T]` does.
- `"text"[i..j]` is a `str` (a copy of that part, as `str_slice` always was); `t[..]`, `t[i..]`, `t[..j]` work too.
- C meaning: `struct { array* base; size_t off; size_t len; }` and `base->data[off + i]` after a check. No new C feature is used.
- There is no `slice_from(ptr, len)`: a slice's base is always a counted texel array, so it can outlive the array growing. To read C memory use `array_from(p, n)` (a copy, see the raw-memory section); to keep it in place use the pointer.

### Writing numbers and text

- **Digit separators:** `1_000_000`, `0xFF_FF`, `0b1010_0101`, `1_0.5`. A `_` must sit between two digits (`1__0`, `1_`, `0x_F` are errors). The value is the same
  number without the `_`.
- **Long strings:** a `\` at the end of a line inside a string joins it to the next line, dropping that line's leading spaces. A `"""` block is raw lines:
  the newline after the opening quotes and the last newline are dropped, and the indentation of the closing `"""` is removed from every line (a text line
  indented less than that is an error). `#{...}` holes and escapes work as in a normal string; a hole must close on its own line.
- **Folded at compile time:** `"a" + "b"` of two string literals is one literal (no run-time concatenation).

### Types as arguments

A function is generic without writing `[T]` in several ways. The brackets appear only on a *declaration*; a call is always `f(args)`.

- **`fn f[T](x: T)`**: as before. `T` is worked out from the arguments.
- **One-letter capitals:** `fn twice(x: T): T` is the same. A single capital letter in a parameter or result type that is no declared type, class, alias or generic is a type parameter. A longer name is never one: a typo (`Strng`) stays the error `unknown type`.
- **`x: auto`:** a type parameter of its own for this one parameter, and `typeof(x)` names it: `fn twice(x: auto): typeof(x)`. `typeof(expr)` also works inside the body and as a type (`let y: typeof(x) = ...`). `auto` and `type` only exist as the type of a function parameter.
- **`T: type`:** an ordinary parameter that the caller fills with a type, for the case no other argument carries it: `fn zero(T: type): T`, called `zero(i32)`, `parse(text, f64)`, `size_of_t(Point)`.
  It takes no run-time argument and no place in the C function. Passing a variable is an error (a type is not a value). It may be written named, in its own place (`parse(text, T: f64)`); other named arguments are still not built for generic functions. A method may take one too.
- **A type test is an ordinary `if`:** `T == i32`, `T != str`, `typeof(x) == typeof(y)`, joined with `!`, `&&`, `||`. When every operand is a type, the test is decided while checking, and **only the branch that applies is checked** (the other may not even make sense
  for this type: `return x.len()` for an `i32`). What follows a branch that returns is not checked either, so `compile_error("...")` at the end of a function fires only for a type no branch took. The test is on exact type equality (`T == int` does not match `i64`).
  This applies in a generic function's body and in the methods of a generic class (`T` is the class's parameter). Anywhere else a type test is a plain compile-time `bool` (`return T == int`, `T == i32 ? 1 : 2`), but a `?:` or `if` used as a value still checks both branches.
- **Wanted, not built:** the doc tool lists the types an `auto` or generic function handles (`int | str`), read from its type
  tests. It can say "only these" when the function ends in `compile_error`.
- **`compile_error("message")`:** stops checking with that message, and says which types the instance was made for ("while checking the instance with T = str"). The message is a plain string literal.

All of it is settled by the checker, as generics are: one copy of the code per type, no type value at run time, so the C backend, the interpreter and the JIT run the same code (`tests/texelc/types_as_args.texel`).
Not built yet: `T.name`, `T.size`, `T.fields` and `inline for` over fields (reflection), `has_method(T, "name")`, functions that return a type, a `where` clause. See docs/TYPE_STUDY.md.

### Inline arrays
`int[8]` is exactly eight `int`s stored where the value is; `int[..8]` is up to eight, with a length. They are values: assigning or
passing one copies it, and a struct holding one is a single block of memory.

```
struct User
  scores: int[8]                 # starts as all zeros
  tags: u8[..4]                  # starts empty

var u = User()
u.scores[0] = 10
u.tags.push('a')                 # also `pop()`, `clear()`; `len` on both kinds
for i, x in u.scores
  print("#{i}: #{x}")
let grid: int[3] = [1, 2, 3]
var cells: f64[4][4]             # an inline array of inline arrays
```

An index outside the array, a `push` onto a full one and a `pop` from an empty one stop the program, naming your line; a constant
index outside is a compile error. Elements are plain values for now: numbers, `bool`, plain enums, and structs of these. No slices
of them, no `==`, no printing of a whole one. The size is a number or a `const`: `int[..MAX]`.

### Inline strings
`str[..16]` holds up to 16 bytes of text where the value is, with no allocation.

```
struct User
  name: str[..16]

var u = User()
u.name = "ann"              # copies the bytes; a longer string stops the program
u.name.append("a")          # also `push(byte)`, `pop()`, `clear()`, `len`, `[i]`
print(u.name)               # printing, `#{...}` and `==`/`!=` work directly
greet(u.name.to_str())      # anywhere a `str` is wanted, say so: it makes a new string
```

### Flat structs: saving a value as bytes

```
flat struct Save
  hp: int = 0
  name: str[..16]
  path: Pos[..64]          # Pos is a flat struct too

let data = save.to_bytes()           # array[u8]
var loaded = Save()
if !loaded.from_bytes(data)          # false: the data is wrong, and `loaded` is unchanged
  print("bad save file")
```

The bytes are the fields in order, little-endian, without padding, the same on every platform (`int` and `uint` take 8
bytes). Fields may be numbers, bools, enums without values attached, inline arrays, `str[..N]` and other flat structs
declared in the same file; anything else is a compile error. Reading checks the total length, every capacity, bool and enum.
There is no version number in the data: a file saved by one definition of the struct is not readable by a changed one.

### Pooled structs: many linked values without reference counts

```texel
pool struct Node
  val: int = 0
  next: Node?                    # empty until set

fn main()
  var nodes = Pool[Node].new()
  let a = nodes.add(val: 1)
  let b = nodes.add(val: 2, next: a)
  print(b.next.val)
  var total = 0
  for n in nodes                 # every live node
    total += n.val
  print("#{total} #{nodes.len}")
  nodes.remove(a)
  print(b.next.alive)
# expect: 1
# expect: 3 2
# expect: false
```

A `Node` is a handle into a `Pool[Node]`; fields read and write as with a class. The pool owns its nodes and frees them when
it goes away. Using a removed node stops the program, as does removing it twice or through another pool. Handles are not
reference-counted, so cycles of nodes need nothing special. Compiled code is faster than with classes (1.4 to 1.5 times on
the programs in `POOLS.md`); the interpreter and `--jit` are slower with pools. A pool cannot be a top-level variable yet.

### Which to use

| You want                                                             | Use                                         |
|----------------------------------------------------------------------|---------------------------------------------|
| ordinary data, shared freely                                         | `class` (counted, the default)              |
| a small fixed or bounded list or text inside a value                 | `T[N]`, `T[..N]`, `str[..N]`: no allocation |
| many linked values (trees, graphs, entities) with their own lifetime | `pool struct`                               |
| to save a value to a file or send it                                 | `flat struct`                               |
| full control, C layouts and pointers                                 | `struct` and `unsafe`                       |

## Operators and conversions

- Conditions must be bool-like (bool, integers, floats, pointers, nullable classes), as in C; a
  `str`, struct or array is not a condition.
- `+ - *` on **signed** types abort on overflow; `/ %` by zero, bad shifts and float-to-int overflow
  abort too. In C these are undefined behaviour. Unsigned arithmetic wraps, as in C. `+% -% *%` wrap
  on purpose (also for signed types, where C cannot). `+| -| *|` **saturate**: the result stops at the type's
  minimum or maximum (`200u8 +| 100u8` is 255, `-100i8 -| 100i8` is -128), as in Zig. All six have compound forms
  (`x +|= 1`, `x +%= 1`). C23's `ckd_add` etc. are the checked forms.
- No implicit conversions between numeric types: write `x as i64`.
- Mixing `& | ^ << >>` with comparisons or `&&` with `||` needs parentheses (C's precedence is kept
  but the ambiguous mixes are errors).
- `a ? b : c`, `a ?: b` (C's, without needing GNU), `a ?? b` (the value, or `b` if it is NULL/an error).
- Operands and arguments run left to right (C leaves this unspecified).
- **Operators for your own types** are functions named by the operator: `fn +(a: Vec2, b: Vec2): Vec2`, `fn *(k: double, v: Vec2): Vec2`,
  `fn -(v: Vec2): Vec2` (unary), `fn ==(a, b): bool`. They are overloaded by operand types (that is the only
  overloading texel has), at least one operand must be a struct, class or enum of yours, and the comparisons
  must return bool; `!=` follows from `==`, and `+=` from `+`. Literals keep their usual type, so write `v * 2.0`.
  In C: a function `Vec2 vec2_add(Vec2, Vec2)` and a call to it that the compiler writes for you.
- **Array arithmetic** (as in Odin): `[1, 2, 4] + [3, 2, 0]` is `[4, 4, 4]`, `xs * 2` and `2 * xs` apply the
  operator to every element, `a == b` compares lengths and elements. Lengths must match or the program aborts.
  Written in texel in `std/prelude.texel` (`zip_with`, `map`, `array_eq`). In C: a loop you would write by hand.
- **Spread** `...`: `[0, ...xs, 9]` builds a new array from pieces; `P(...p, x: 7)` copies a struct and changes
  fields (the spread goes first; later fields win). A call cannot take a spread (arrays have no fixed length).

## Comments

- `# ...` to the end of the line (`## ...` is the same, kept for documentation comments); `#[ ... ]#` over several lines or inline. Block comments nest, so any block of code can be
  commented out whatever it contains. Put a block comment on its own lines or after code, not before code at the start of a line.

## Blocks, braces and lines

C expands to the same blocks, statements and expressions; only how they are written differs. Three ways to write a block, freely mixed:

- **Layout:** the indented lines under a header are its block, a newline ends a statement. A line is indented with spaces. A **tab** is only allowed between the things of a line, where it counts as one space
  (to align declarations and comments); a tab that indents a line is an error, since how wide it is would change what the layout means. A line of only spaces and tabs is blank, and `texel fmt` leaves inline tabs alone.
- **`;`** ends a statement wherever it stands, and is never required: `let a = 1; let b = 2`. At the end of a line it does nothing.
- **Braces:** a `{` where a block would start opens one, closed by the matching `}`: `fn sq(a: int): int { return a * a }`,
  `if x { a() } else { b() }` (`else` may follow the `}`), `match n { 1 => "a"; _ => "b" }`, and `test "x" { ... }` for a call that takes a block.
  Braces only change where a block begins and ends: inside them a newline or a `;` still ends a statement, none is required, and a block may be indented
  instead of braced (the `}` closes it too). A body on the header's own line without braces is an error that says so.
- **May the body sit on the header's line?** Only when the compiler can tell where the header ends. `if`, `elif`,
  `while`, `for`, `match` and `fn` end in an expression or a signature, so their body needs `{ }` or a new, indented line
  (`else` follows `if`). Tags, `defer` and `unsafe` end where the word ends: `defer close()` is fine.
- **Tags** (`@name`, `@name(args)`) apply to what follows: one item, on the same line or the next, or a group in `{ }`
  or indented under them. A tag never makes a scope.
- **Calls without parentheses** only start a statement, and the first argument is a name or a literal: `print "hi"`,
  `print x`, `test "adds" { ... }`. Commas add arguments. Anywhere else write `f(x)`: `f -1` subtracts, and `let g = f`
  names the function.
- **A statement goes on to the next line** when a bracket is still open, when the line above ends with an operator or `,`, when the next line starts
  with an operator that cannot start a statement (`&&`, `||`, `==`, `|>`, `.`), or when the next line is indented deeper than the statement's first line
  and the statement is a value (`let x = a`, `x = a`, `return a`) so that a wrapped `- b` or `* c` can lead it. Not under a block header
  (`if`, `while`, `for`, `match`, `fn`): there the deeper line is the body.
- A statement that only computes a value and does nothing (`- b` on its own line, `a + 1`, a bare name) is an error, "this value is never used", so a flat
  wrapped line cannot silently become a no-op.
- Parameter lists and named-argument lists may put one item per line and drop the commas; commas still work, also at the end of a line.
- The debugger and `texelc dbg` step by source line, so `a; b; c` on one line is one step. The REPL keeps asking for more lines while a `{` is open.
- **Fields** whose names start with `_` and a letter (`_cache`) are private to the file that declares them, like private functions and types.
  Tuple members (`_0`) stay public.

## Control flow and errors

- Everything is an expression: `let x = if c ... else ...`, a `match` returns a value, the last
  expression of a function is its result.
- `defer expr` runs when the scope ends, on every way out (`return`, `break`, `continue`).
- `errdefer expr` is a `defer` that runs only when the function then returns an `err` (from `?` or `return err(...)`); it needs a function that returns a `Result`.
- **Contracts:** lines at the start of a function say what it needs and what it gives, checked in every build:

  ```
  fn take(k: int, items: array[int]): int
    require k >= 0, "k is positive"     # the message is optional
    ensure result <= k                  # `result` is the returned value
  ```

  A failed `require` names the line of the call (not through a function value or an interface); a call whose constants break one is a compile error.
  `ensure` is checked on every `return` and at the end of the body, not when `?` passes an error up. Not for generator or async functions.
- `Result[T, E]` / `Option[T]` are ordinary enums; `expr?` returns early from the function on
  an error, `ok(v)`, `err(e)`, `some(v)`, `none` build them. There are no exceptions.
- Runtime errors (overflow, index out of range, NULL reference, `panic`) print
  `texel: message at file:line` to stderr and exit with status 101, in every build mode.
- `do` starts a scope of its own inside a block.
- **A raw pointer in a signature needs `unsafe`.** Calling a function, or using it as a value, when a parameter or the result holds a `T*` is
  only allowed inside `unsafe` (`needs-unsafe`), so safe code cannot hand a helper a bad pointer. `@trusted` on the function says "no argument can
  make this corrupt memory" and lifts that; the compiler does not check the promise, and `check --unsafe-report` lists every one.
- **A type that holds a raw pointer belongs to its file.** Outside it, changing any field, or building it with fields given, needs `unsafe`
  (`pointer-field`), since a length must agree with its pointer and the compiler cannot tell which field that is. `@trusted` on the type makes
  building it free (`Arena`), not changing it.
- **`as` never changes a value.** Between integer types, a conversion that can lose data (narrower, or signed to unsigned and back) is checked
  when the program runs and aborts if the value does not exist in the target; a constant that does not fit is a compile error
  (`cast-may-lose-data`). `x as% u8` keeps the low bits, for hashing and bit work. Enum and `bool` to integer are not checked.
- **Warnings.** `unused-variable` (a `let` or `var` nothing reads; a name starting `_` is exempt), `unreachable-code` (after `return`, `break`,
  `continue`, `panic`, or a `match` whose arms all leave) and `escaping-local` (returning `&x` of a local) and `c-result-ignored` (a C function that reports failure in its result, such as `fclose` or `remove`, called for its effect), `shadowed-variable` (an inner name hides a
  variable of the function; not when the new one is made from the old, as in `let x = x + 1` or `if let some(v) = v`), `unused-parameter` (plain
  functions only: not methods, `@export`s, lambdas or functions passed as values) and `float-equality` (`==` or `!=` between two floats when neither
  is a literal), `distinct-math` (`*` or `/` between two values of a distinct type) and `not-freed` (memory from `alloc`, or a C
  resource, that the function only uses: not freed, returned, stored or passed to a texel function; it does not follow paths, so an early
  `return` before the `free` is not seen), and `close-unchecked` (a file opened to write, written and never `close`d or passed on: it still
  closes, but an error at that step is lost). The program is still accepted;
  `--deny-warnings` refuses it, `@allow(unused_variable)` on a function or type silences one, and `std/` is never reported. The editor shows them.
- **Crashes C leaves to the system.** Reading through a NULL raw pointer is checked and stops like any runtime error. Recursion past the end of the
  stack prints `texel: stack overflow` (compiled programs on Linux, macOS and BSD, main thread; not on Windows or in other threads).
- **A result must be used.** A statement that calls a function and drops what it returns is an error (`ignored-result`), wherever the statement is: also
  at the end of an `if` or `match` branch. `let _ = f()` drops it on purpose (it binds nothing, so it can be repeated). A function written `@discardable`
  may be called for its effect alone (`advance`, `Map.remove`); that never silences a `Result`, whose error would be lost. `await` and `?` follow the
  function they apply to. Calls into C (`import c`) are exempt, as is the top level of the REPL.
- **Do not change the length of an array inside `for x in a`:** a `push` or `pop` there aborts with the file and line, on every backend (as adding a key to
  a `Map` does). Writing elements is fine, and so is changing the array and then leaving the loop with `break` or `return`. To grow an array from its
  own elements, loop over `0..n` with `n` read before the loop.
- `match` arms: a leading `|` is optional (`| 1 => ...` and `1 => ...` are the same), a comma means one of several (`1, 2 => "low"`; each alternative
  is its own arm with a copy of the body, so they cannot bind names yet), and `pattern if condition => body` is a guard: the first arm whose pattern fits
  and whose guard holds runs. The guard sees the names the pattern binds. Guards are evaluated in order and only until one holds; an arm with a guard
  does not count as covering its variant, so the `match` still needs an unguarded arm for it (or `_`). A plain number or text has no name to bind:
  write `_ if n < 0 => ...`. A bare `|` inside a pattern is an error (it would mean bit-or): write the comma.
  C meaning: the arm is chosen first, in a variable, by a chain of `if`s; then a `switch`-like chain runs on that number.
- A one-line arm may be a statement: `ok(v) => n = v`, `err(e) => return err(e)`, `_ => break`, `_ => continue`. It is a block of one statement, as if it
  were written on its own lines, so a `match` where every arm returns ends the function.
- The prelude has small helpers for the two enums (plain functions, like the array ones): `is_ok(r)`, `is_err(r)`, `unwrap_or(r, fallback)`,
  `map_err(r, f)` for `Result`, and `is_some(o)`, `is_none(o)`, `value_or(o, fallback)` for `Option`.
- `elif c` means `else if c` (both are fine, also after a `}`); `elsif` and `elseif` are errors that say so.
- `if let some(v) = o ... else ...` (also `else if let`) is a `match` on `o` with that pattern and a `_` arm for the `else`.
- A function written inline may name its result type, `fn(a: int): int a * 2`, and a block body may use `return` once that type is known (written, or
  given by where the function is passed or stored); without it a `return` with a value is an error that says so. An inline function works on a copy of what it
  captures, so assigning to a captured name is an error that says so.

## Generators (`gen fn`, `yield`)

A function written `gen fn name(params): T` hands out values of type `T` one at a time with `yield v`, and runs only as far as
whoever asks for the next one. Calling it gives a `Gen[T]` and runs nothing yet:

```
gen fn count(n: int): int
  var i = 0
  while i < n
    yield i
    i += 1

for x in count(3)        # 0 1 2
  print("#{x}")
let g = count(2)
g.next()                 # some(0); then some(1); then none, for ever
```

`for x in g` is `while g.advance()` with `x = g.value()`; `g.next()` gives an `Option[T]`. A `return` (no value) ends the
generator. Everything that lives across a `yield` (parameters, locals, loop variables, strings, objects) is kept in a
hidden object that the generator owns, so a generator that is dropped half-way lets go of exactly what it holds.
Not C: this is the one place where the compiler rewrites a function into a state machine (it is ordinary texel code
afterwards, so it behaves the same compiled, interpreted and jitted). A generator cannot take `var`/`ref`/`own` parameters
(they would point into a caller's frame that may be gone), cannot be generic or a method yet, and `yield` is not allowed in a
closure. A `match` arm takes an expression, so a `yield` goes in an `if`/`else` chain, a loop or a block. `gen` and `yield` are only in the self-hosted compiler (`texelc`), not in the frozen Nim one.

## Tasks on fibers (`spawn`)

`spawn f(x)` starts `f(x)` as a task: it takes turns with the other tasks of the thread, on its own stack. `f` is an ordinary function. A call that may
let other tasks run is written `await f()` (`docs/CONCURRENCY.md`). This is replacing `async` / `await` below.

```
import std/task

fn square(n: int): int
  let _ = await task.sleep(10)  # other tasks run meanwhile
  return n * n

fn main()
  let a = spawn square(3)       # nothing runs until this task waits
  let b = spawn square(4)
  print(await a.wait() + await b.wait())    # 25
```

- **`await` marks every call that may wait**, so you see where other tasks can change your data. There is no `async` on the
  function: the compiler works out which ones wait, and an `await` is an error where it is missing and where nothing waits. One
  `await` covers a method chain (`await a.wait().is_ok()`), not the arguments of its calls. `await f()?` waits, then `?`.
  A function that may wait cannot be given to C as a callback.
- **`fn await(int): int`** is the type of a function that may wait; `fn(int): int` is one that does not. Calling a value of the
  first takes `await`. A function that never waits fits where one that may is expected, not the other way round. Nothing is
  written on a function itself; a method of an interface, which has no body, is written `fn await name(...)` when its
  implementations may wait. So a function taking a `fn await` counts as waiting even if given one that does not.
  An `action()` of `cli` or `repl` may `await`: the library runs it as a task.
- The arguments are worked out when `spawn` runs. A task cannot be lent a variable (`var` parameters): share a class object or an array.
- `spawn` gives a `Task[T]` (`TaskUnit` without a result); `wait()` gives the result.
- `task.sleep(ms)` and `task.yield_now()` let other tasks run. `main` waits for every task before the program ends.
- A wait that nothing can end stops the program (`deadlock`), and so does overflowing a task's 256 KB stack.
- Runs compiled, in the JIT and in the interpreter; on x86, ARM, RISC-V, Windows and other Unix systems, and compiled to wasm
  (Asyncify). **Not yet:** the REPL, deadlines, and waiting for tasks at the end of a thread's
  function (`wait()` for them there, or spawn them in a `tasks` block).

### `tasks` blocks, errors and cancellation

```
fn fetch(url: str): Result[int, str]
  await task.sleep(10)?           # an error once this task is cancelled
  return ok(url.len as int)

fn total(): Result[int, str]
  var sizes: array[Task[Result[int, str]]] = []
  tasks?
    sizes.push(spawn fetch("a"))
    sizes.push(spawn fetch("bb"))
  # both have ended here, and neither failed
  return ok((await sizes[0].wait() ?? 0) + (await sizes[1].wait() ?? 0))
```

- A `tasks` block ends only when every task spawned in it has ended, also those spawned by functions it calls. So does every way
  out of it: `return`, `?`, `break`.
- `tasks?` also watches the tasks it spawns that return a `Result`: the first `err` cancels the others and is returned from the
  enclosing function, whatever that function was about to return. Their error type must be the function's. It applies to the
  `spawn`s written in the block, not to those inside functions it calls. `break` and `continue` cannot leave one.
- `t.cancel()` cancels one task, and the tasks of the `tasks` blocks it is in. Nothing is killed: its `sleep` and `recv` calls
  fail from then on, and it runs to its end, so `defer` still cleans up and `wait()` still gives what it returns. A task busy in
  `wait()` for another one keeps waiting, and one that never looks is not stopped. It does not count as a failure in `tasks?`.
- Cancellation is cooperative: from then on `task.sleep` returns an `err` in that block and its tasks, so `?` leaves and `defer`
  runs. A loop that never sleeps can ask `task.cancelled()`.
- Leaving a block with an `err` of its own (in a function returning a `Result`) cancels its tasks.
- A `spawn` of a function returning a `Result`, with nobody to see it, is a compile error: use `tasks?`, `wait()`, or `let _ =`.
- `spawn background f()` leaves the task outside the block: it belongs to the program.
- `@nowait` on a function or method is a compile error if anything it calls may let another task run.

### Channels, mailboxes, and waiting code from plain code

```
import std/task

fn worker(ch: Chan[int]): int
  var total = 0
  while true
    match await ch.recv()            # none once the channel is closed and empty, or on cancellation
      | some(v) => total += v
      | none => break
  return total
```

- `Chan[T]` is an unbounded queue between the tasks of a thread: `send` never waits, `recv` waits, `close` ends the receivers.
- `await task.receive(box)` waits for a thread's mailbox without stopping the other tasks of this thread.
- `task.run(fn() await serve(job))` runs waiting code from a function that may not wait and gives its result: a thread's
  function uses it, since `spawn_thread` takes a plain `fn`.
- There is no `async fn` and no `std/async` any more.

## Other programs (`import std/process`)

```
let done = await process.run(["git", "status"])?     # done.code, done.out, done.errors
let child = process.start(["ping", "host"])?
for await chunk in child?                            # its output as it arrives
  print(chunk)
```

- The command is a list: no shell reads the arguments, so nothing needs quoting and user text cannot become a command.
- `run(args, input: text)` feeds the program while it reads both of its outputs; a non-zero exit is not an `err`, look at `code`.
- `start` gives a `Child`: `read`, `write`, `close_input`, `wait`, `kill`; `errors: true` captures the error output too
  (`read_errors`).
- **A child that is closed or dropped while still running is killed**, so a cancelled task leaves nothing behind. `wait()` for
  it to let it finish.
- POSIX and Windows (there `.bat` and `.cmd` files are refused); not in WebAssembly. No working folder or environment options yet.
  Writes to a child's input on Windows are retried every 10 ms when it is not keeping up.

## Generic methods

A method of a `struct` or `class` may have type parameters of its own, written like a generic function's:

```
class Box[T]
  v: T

  fn to[U](self, f: fn(T): U): Box[U] = Box[U].new(v: f(self.v))

let label = Box[int].new(v: 5).to(fn(x) "n#{x}")
```

- The types are worked out from the arguments and the expected result, and a copy is made for each: calls are direct.
- A subclass inherits them but cannot override them, and an interface cannot hold one.
- Like generic functions, they take no `var`/`ref` parameters, defaults or named arguments.

## Generic interfaces

An interface may have type parameters, written like a generic class's. Classes and generic classes list it with the types filled in:

```
interface Source[T]
  fn next(self): Option[T]

class Words < Source[str]
  left: array[str] = []

  fn next(self): Option[str]
    if self.left.len == 0
      return none
    return some(self.left.remove_at(0))

class Mapped[T, U] < Source[U]
  from_: Source[T]
  f: fn(T): U
  ...

fn drain(s: Source[T]) ...      # T is inferred from whatever class is passed in
```

- `Source[str]` is a type: a variable, field or `array` can hold any class that lists it.
- An interface may extend another (`interface Named[T] < Source[T]`) and give default methods.
- A generic class may list interfaces, but still cannot have a base class.
- A generic function whose first parameter is `self: Source[T]` also reads as a method: `words.drain()`.

## Calling a function held in a field

`o.f(x)` calls the function in field `f`. A method named `f` wins over the field, and the field wins over a free function `f(o, x)`.

## Streams (`import std/stream`)

```
for await line in stream.by_line(conn).filter(fn(l) l.starts_with("error"))?
  print(line)

await stream.items(["b\n", "a\n"]).pipe(sorter)?                 # sorter = process.start(["sort"])?
let sorted = await stream.by_line(sorter).collect()?
```

- **Start:** `stream.from(source)`, `stream.items(array)`, `stream.from_channel(ch)`, `stream.by_line(chunks)`; `files.open_lines(path)` in `std/stream/files`.
- **Stages:** `map`, `try_map` (the first `err` ends the stream), `filter`, `take`. **End:** `for await`, `collect()`, `pipe(sink)`.
- **Your own:** list `stream.Source[T]` (a `next(): Result[Option[T], str]`) or `stream.Sink[T]` (`write`, and `finish` if it must flush).
- A `net.Conn` and a `process.Child` are both a source and a sink of `str`.
- Nothing is read until asked for. Nothing needs closing: a connection, file or program closes when the last reference goes away.
- A stage is slow in the interpreter (tens of microseconds per value): pass chunks or lines, not single bytes.

## `for await`

`for await x in thing` takes `thing.next()` each turn, waiting for it, until there is no more. A connection gives its chunks,
a channel its values. When reading can fail the loop is written `for await x in thing?`: the `?` shows that the function may
return from there. A channel cannot fail, so it takes none. For a class of your own, give it `next(): Option[T]`, or
`next(): Result[Option[T], E]`; `next` has to be a method that waits.

## TCP connections (`import std/net`)

```
import std/net

fn echo(conn: net.Conn): Result[Unit, str]
  for await chunk in conn?             # until the other side closes; a failed read returns the error
    await conn.write(chunk)?
  return ok(Unit())

fn main()
  match await net.serve(8080, echo)     # each connection is a task of its own
    | err(why) => print(why)
    | ok(_) => return
```

- `net.connect(host, port)`, `net.listen(port, host)` with `accept`, `serve` and `port()` (after `listen(0)`), and on a
  connection `read`, `read_into(your_array)`, `write`, `close` and `fd`. A connection also closes when its last reference goes.
- Every waiting call returns a `Result`. `t.cancel()` and a failing `tasks?` block make it `err("cancelled")`.
- Writing waits while the other side is not keeping up, so memory does not pile up.
- Works compiled, interpreted, with `--jit` and on Windows (`ws2_32` is linked for you); not in WebAssembly.
- Limits: looking up a host name blocks every task while it lasts; no timeouts of its own (cancel the task); a listener on
  every interface is IPv4 only; no TLS, no UDP.

## Threads (`import std/thread`)

```
import std/thread

fn work(n: int): int                       # a plain function, no captures: a `fnptr`
  var t = 0
  for i in 0..n
    t += i
  return t

fn main()
  let a = spawn_thread(work, 1000)          # starts a thread; the argument is copied for it
  let b = spawn_thread(work, 2000)
  print("#{a.join()} #{b.join()}")          # waits, gives the result (also a copy)
```

- **Nothing is shared.** Reference counts are not atomic, so a thread gets a deep *copy* of its argument and its result is copied back.
  Mutating the original after `spawn_thread` does not reach the worker, and the other way round.
- **What can cross:** numbers, `bool`, `str`, plain enums, enums with payloads (`Option`, `Result`, your own), classes, and arrays and
  structs of those, nested. Anything else is a compile error that says why (raw pointers, functions, `weak`, `own`, C structs, classes
  with subclasses or interfaces). To send several values, use a struct. A class is copied field by field and keeps the shape of the graph: an object
  that is reached twice is copied once, and a cycle comes back to its own copy. A class can define `fn thread_copy(self): T` to say how
  it is copied itself.
- **One argument, one result.** `fn(A): T` with `T` not `void` (return `true` if you have nothing to give back).
- **A thread you drop without `join` is waited for**, never detached. A worker that aborts (a panic) ends the whole program, as in C.
- **Where there are no threads** (the interpreter, the TinyCC JIT) the worker runs at once, inside `spawn_thread`; the output is the same.
  The tag `threads` says which: `@threads` / `@!threads`.
- **Built from smaller pieces you can use yourself, in `unsafe`:** `raw_thread_start(entry, p)` / `raw_thread_join(h)` (entry is a
  `fnptr(c.void*)`; compiled with threads, the build gets `-DTX_THREADS` and `-pthread`), `sendable_copy(x)`, and class references through
  `void*`: `obj as c.void*` gives the pointer *one reference* and `p as Class` takes it back (like Rust's `Box::into_raw`/`from_raw`; useful
  for a C callback's user-data pointer). Casting it twice leaks or double-frees: it is in the `unsafe` tier.
- **`f[A, B]` as a value:** a generic function with its type arguments written out is a function pointer, so `thread_entry[A, T]` can be
  passed where a `fnptr` is wanted.
- **Top-level variables are per thread:** every thread has its own copy, built from the initial values when the thread starts (so each
  thread has its own scheduler too). A worker does not see what the starter changed, and what it changes the starter does not see: give it
  what it needs as its argument. This is the same where there are no threads (the interpreter, the JIT, WebAssembly), where the worker runs
  inside `spawn_thread` on fresh copies. The pool threads of a `parallel for` are not such threads: they see the loop starter's values.
- **Not there yet:** a worker pool, copying `weak` fields and class hierarchies.

### Handing over without a copy: `move`

```
var pixels = load_image()
let t = spawn_thread(blur, move(pixels))     # the thread gets the elements themselves
box.send(move(samples))                      # the same through a mailbox
```

What is handed over is arrays of plain values (numbers, bools, structs of them): `a` itself, or those inside a struct,
object or array (`move(job)` with `job.pixels`). Everything around them is copied as usual, so millions of small objects
are no faster to send. A value that holds no such array is a compile error. A moved `Map` reads as empty to another name
for it; one array reached twice inside the value stops the program. Using the variable again does not compile, until it is given a new value. Other names for the same array, slices
included, find it empty: reading an element or adding one stops the program with "use of moved data".

### `parallel for`: one loop over several cores

```
parallel for i in 0..out.len
  out[i] = blur(image, i)

parallel(threads: 4, chunk: 1024) for i in 0..n     # how many threads, and how many indexes a thread takes at a time
  ...
```

The indexes run in any order, several at once; the loop is over when all have run. In the interpreter, with `--jit` and on
WebAssembly it is an ordinary loop. The compiler refuses what would be a race:

- The loop writes its own locals and `out[i]` (a field of it too), where `i` is the loop's variable. An array written that way
  is used only as `out[i]` and `out.len`. Functions the loop calls write only their own locals.
- It may read anything (arrays of arrays, strings, objects), but may not create a string, array or object, nor keep or
  return a reference to one (the `@nogc` rule): reference counts are not thread-safe.
- No `break` or `return` (`continue` is fine), and no function pointers or stored functions.

Under `unsafe`, the loop may write anywhere (`p[i * 2] = i`) and races are yours to avoid. The counting rule then holds
strictly: since anything may change, reading an array of arrays or passing a `str` element on is refused too.
Not checked: two names for one array (`out` written, and the same array read under another name) is a race, though never a
read or write out of bounds.

A parallel loop cannot call a function that runs one itself.

**`parallel sum`** adds up one expression over a range, and is a value:

```
let total = parallel sum for i in 0..a.len
  a[i] * a[i]
```

It takes the type of the expression (with `u8` elements, write `a[i] as int` to sum without overflow) and is 0 for an empty
range. The range is cut into 64 pieces (or pieces of `chunk`), whatever the number of threads, so a float total is the
same on every machine; it can differ in the last digits from an ordinary loop, which adds in another order. For longer
work, put it in a function and sum its calls.

### Mailboxes: talking to a running thread

```
let jobs = Mailbox[int].new()
let worker = spawn_thread(serve, jobs)     # the worker gets another handle on the same queue
jobs.send(7)                               # copies the value in; never waits; false once the mailbox is closed
jobs.close()                               # no more messages; the queued ones can still be received

fn serve(box: Mailbox[int]): int
  ...
  match box.recv()                         # waits for the oldest message: some(v), or none when closed and empty
    | some(v) => ...
    | none => ...
```

- **Many to many:** any thread with a handle can send and receive; each message goes to one receiver, in the order sent.
- **Copies, not sharing:** a message is a copy made by the sender, so the two sides never use one object. `try_recv` does not wait.
- **Without threads** (the interpreter, the JIT) the worker has run to the end when `spawn_thread` returns, so a `recv` that nobody can
  answer stops with "deadlock". Conversations that go back and forth need real threads (compiled).
- **In an async function:** `match await box.recv_async()` waits without blocking the other tasks of the thread. It looks again every
  2 ms, so a message can wait up to 2 ms (no wake-up from another thread yet).
- **Not there yet:** `select` over several mailboxes, timeouts, bounded queues, send-only or receive-only handles.
- **Underneath, for `std`:** `rt_call(T, "name", args)` and `rt_ptr("name", args)` call a function of the runtime header by name (`unsafe`),
  `zeroed(Class)` makes an object with every field zero (so a copy can point back at itself before it is filled), and `obj as u64` /
  `addr as Class` turn a class into its address and back (the second gives a new reference, so the object must still be alive).

## Named arguments
`f(1, c: 3)`: positional arguments first, then `name: value` for the rest, in any order; a parameter you leave out takes
its default (see default values in the function's declaration). Works for functions and methods; C functions have no
parameter names, so they take positional arguments only. An unknown or doubled name is an error.

## Calling and being called from C

- `import c "header.h" as lib` reads the header with libclang when you build (needed only on the
  developer's machine) and gives you `lib.function`, `lib.struct_name`, constants. Calls must be
  inside `unsafe`.
- A C struct is a texel struct with the same layout (checked against the C compiler's `sizeof` and `offsetof`). A member that is a C array
  (`char name[12]`) reads as a pointer to its first element, as in C, and needs `unsafe`. A C struct can be declared without a value
  (`var s: st.stat`) or made with `zeroed(st.stat)`: all bytes 0, like `= {0}`. Both are allowed only for C structs. A C `union` is a struct whose
  members share their bytes: `Num(i: 5)` sets one member, any can be read. Bit-fields (`s.a`, wrapping to their width) and nameless struct or union
  members (`s.i`) work like ordinary members; a struct with a member of an unnamed type stays opaque (pointers still work, and the error says why).
  A function parameter written as an array (`const uint8_t sig[64]`, `uint8_t out[]`) is a pointer to its element, as C adjusts it; an array of
  arrays (`const int m[][2]`) is not supported yet.
- **Pooled structs.** `pool struct Node` makes `Node` a handle into a `Pool[Node]` (`var nodes = Pool[Node].new()`, `nodes.add(val: 1)`,
  `nodes.remove(a)`, `for n in nodes`, `nodes.len`, `a.alive`). Fields read and write like a class; a removed node's handle stops the
  program. See `POOLS.md`.
- **Call shapes.** Lines under an `import c` say what a C function receives, by position, when it takes a pointer and a length:

  ```
  import c "unistd.h" as un
    fn write(fd, data, data.len)
    fn read(fd, var data, data.len)

  let sent = un.write(1, data)     # a str or an array of bytes; no `unsafe`
  let got = un.read(0, buf)        # fills at most buf.len
  ```

  The caller passes each name once. `var data` is a buffer C writes into (required when C's pointer is not `const`). A `void*` or `char*` takes
  bytes; a typed pointer takes an array of that type, and the length counts elements. Constants may be listed (`fn fwrite(data, 1, data.len, f)`),
  and any other raw pointer the caller passes still needs `unsafe`. Like `@trusted`, a shape is a promise the compiler cannot check: that C
  stays within the length and does not keep the pointer after the call. `check --unsafe-report` lists every one.
- **What closes what.** `fn thing_new(n) closed by thing_free` under an import makes `not-freed` warn when a result of `thing_new` is never
  given to `thing_free`. libc's `malloc`, `calloc`, `strdup`, `strndup`, `fopen`, `tmpfile`, `popen` and `opendir` are known without it.
  On its own the line changes nothing about the call: it still needs `unsafe` unless it also has a `.len`.
- `rt_call(int, "tx_errno")` is C's `errno` right after a failed call (`tx_clear_errno` sets it to 0 first); the interpreter saves it after every
  libffi call, so the three backends agree. Read it before calling anything else.
- On Linux and macOS the headers are read with `_POSIX_C_SOURCE=200809L` set (the C11 mode hides `lstat`, `fsync`, `st_mtim`, ...); `-D` can change it.
- `@export` also takes a list of this file's functions and types, to show a library's C interface in one place:
  `@export { parse, render }`, or one name a line, indented.
- `@export` on a function or class makes it part of a C library (`texelc build --lib` writes
  `libx.so` and `x.h`); Python's `ctypes` and plain C have been tested.
  A library may be called from any number of threads (it is built with `-D TX_THREADS`), and unloaded. Each calling thread has its own
  globals, set up by its first call, as texel's own threads have; share data by passing it in. Not yet: a thread's globals are not released
  when it ends, and a callback that C calls on a thread which never called an exported function does not set them up.
- `c_str(s)` is a `c.char*` for a `str`, and stops the program if the text holds a NUL byte, where C would see only part of it. `s.ptr` is the
  `str`'s bytes as a `u8*`, for C functions that take a length (do not write through it). A plain literal can be passed where C takes a `const char *`.
- The format of `printf`, `fprintf`, `sprintf`, `snprintf`, `dprintf` and `syslog` is a literal, and each argument is checked against its
  conversion and converted to the exact C type (`c-format`): `lc.printf("%d of %lld\n", n, total)`. `%n` is refused.
- `a.ptr` is the element pointer of an array;
  `sizeof(T)`, `alloc(T, n)`, `free(p)` as in C, in `unsafe`.
- **Distinct types:** `type UserId = distinct int` is a new number type, stored as an `int`. With itself and with written numbers it works like its base type
  (`price + 2.0`, `id == 0`, `price * price`); it never mixes with another type, so passing an `OrderId` or a plain `int` where a `UserId` is wanted is an
  error. `UserId(x)` makes one from the base type (`var best = Meters(1.0)` also works at the top level), `id as int` gets the number back. Only numbers
  can be distinct; for anything else, write a struct. Units are not tracked: `Meters * Meters` is `Meters`, as in C, with a `distinct-math` warning. Indexing an array accepts any integer
  type, distinct ones too.
- **Type aliases:** `type Meters = f64` (C: `typedef double Meters;`) gives a type another name. It is the **same** type, not a new one (for that, see "Distinct types" below; it is a different
  feature), so error messages and `sizeof` see the target. The target can be anything that can be written as a type: `array[str]`, `fn(int): int`, `u8*`, `Box[int]`, another alias.
  An alias of a struct, class or enum also builds values and reaches variants: `type Pt = Point` then `Pt(x: 1)`, `Pt.new()`, `Dir.North` through `type D = Dir; D.North`; a variable of the same name
  still wins, as it does over a type. Aliases are visible across modules as `mod.Name`, private with a leading `_`, and shown by `doc.gen` and `texelc doc` as items of kind `alias`. Not built: an alias with
  type parameters (`type List[T] = ...`), an alias inside a function, and the alias of a nominal type in a `match` pattern (write the type's own name there). A `type` parameter exists (see "Types as arguments" under "Values and types"); a type kept in a variable, a function that *returns* a type, and a general compile-time evaluator (Zig's `comptime` blocks) are not built (docs/SURVEY.md chose to skip a second language of compile-time evaluation, docs/TYPE_STUDY.md plans the rest).
- **Pointer arithmetic**, in `unsafe`, counted in elements of the pointed type as in C: `p + n` and `n + p` (the same as `&p[n]`), `p - n`, `p - q` (an `isize`, both pointers of one type)
  and `p < q`, `p <= q`, `p > q`, `p >= q`. `p == q` was always allowed. A `void*` has no unit: cast it to a pointer of what it holds first. `p[n]` is the element, `p + n` is its address.
- **`array_from(p, n)`**, in `unsafe`: a new `array[T]` holding a copy of the `n` elements at `p` (`T*` where `T` is a number, a pointer or a plain C struct; not a `str`, class or array, which texel counts).
  It is a copy: a later write through `p` is not seen by the array, and the array does not free `p`. For C memory you want to change in place, keep the pointer.
- A 64-bit integer is an address, as in C: `p as u64` and `addr as T*` work inside `unsafe` (other integer sizes do not,
  so a cast can never silently drop address bits). The interpreter written in texel keeps every address in a `u64`.
- A lambda that uses no outside variable can be passed straight to C as a function pointer; a
  named function can too. One that captures a variable cannot (a C pointer has nowhere to keep it).

### Why `fn` and `fnptr` are different types

A C function pointer is only the address of code. A closure needs the code **and** the captured
variables, so it cannot fit in that one address. `fn(A): R` is the pair; `fnptr(A): R` is the bare
address. In your own code use `fn`: a named function converts to it automatically. `fnptr` is for
C APIs that demand a plain pointer (`qsort`'s comparator), where `libc.qsort(..., my_function)` or
a non-capturing lambda works as in C. C libraries that offer a `void *user_data` argument can carry
a closure through it; there is no helper for that yet.

## Compile-time

- `macro name(args)` with `quote` / `$x`: AST in, AST out, written in texel and run at compile time
  (`std/ast.texel`). Macros run in the built-in interpreter, so they need no C compiler. `comp expr` evaluates an expression at compile time. `texelc expand FILE` prints your program after imports and macros
  (what the checker receives, without comments); `texelc tokens FILE` and `texelc ast FILE` show what the lexer and the parser make of a file.
- Macros are hygienic about the locals they introduce: `let tmp` inside a `quote` becomes `tmp__h0_3`, so it
  cannot capture or be captured by the caller's `tmp`. `let it = ident("it")` then `let $it = ...` makes a
  name on purpose.
- **Tags** choose code at compile time, in place of `#ifdef`: `@linux` (or `@!windows`, `@any(linux, macos)`,
  `@all(bits64, !wasm)`) in front of a top-level declaration, a method or a statement keeps it only when the tag holds.
  Built-in tags: the OS (`linux windows macos bsd freebsd openbsd netbsd android ios wasm`, and `posix`), the CPU
  (`x86_64 x86 aarch64 arm riscv64`), `bits32`/`bits64`, the byte order (`little_endian`/`big_endian`: that of the machine texelc runs on, or of the target of a `zig-cc-TARGET` wrapper; another cross compiler is not asked, so code whose result depends on the byte order should look at the memory, as `std/xxhash` does), the backend (`compiled`/`interp`), and `threads` (true when this build can start threads: not the interpreter, not the JIT, not wasm). Your own tags need no
  declaration: write `@gpu` and switch it on with `--tag gpu`. A name within one edit of a built-in tag (`@linx`) is an
  error, because silently turning code off would be worse. The same function may be defined once per tag. In C:
  `#if defined(__linux__)`; here the compiler drops the other versions before checking, so they need not even compile.
- `|>` pipes: `x |> f(a)` is `f(x, a)`, `_` marks where `x` goes.
- `embed("path")` is the text of a file, read when compiling and kept in the program as a string literal, so the program needs
  no data file at run time. The path is relative to the source file that writes the call (a string literal, not an expression).
  In C: C23's `#embed`, or a generated array. The texel compiler uses it to carry `runtime/rt.h` and `std/` inside its own binary.
- `doc.gen(x)` is the documentation of `x` (an imported module, something in it such as `geo.area` or `geo.Polygon.sides`, or a name of this module) as text, read from its `##` comments when compiling and
  kept in the program as a string literal, so it prints the same compiled, interpreted and in the REPL: `print(doc.gen(geo.area))`. `private: true` also shows the `_` items; `format: "md"`, `"html"`, `"man"` or `"json"`
  gives the Markdown, HTML, man-page or JSON form (`text` is the default). Spelled `d.gen(x)` after `import std/doc as d`; a variable, parameter or match binding named `doc` takes the name back. In C: a string constant. See `docs/DOCGEN.md`.
- `const NAME = literal` is written out at every use and has no storage. `var NAME: T = value` at the top level is a global variable, set before `main` runs (C: a file-scope `static` assigned in an init function).

## Running without compiling

- `texelc repl`: an interactive session (declarations, variables that persist, macros, expression echo), run by the
  interpreter. At a terminal the lines are edited with `std/readline`: history (kept in `~/.texel_history`), Tab completion, Ctrl-C to give up the input.
- `texelc run --jit FILE`: the same generated C, compiled in memory by TinyCC (about 10 ms, no C compiler needed) and run. Optional:
  needs a shared `libtcc` (`tools/build-libtcc.sh` builds one next to the texel binary; `TEXEL_LIBTCC` names another). texel loads
  it at run time and never links it (it is LGPL), so a texel without it still works. `texelc same FILE` compares compiled, interpreted
  and jitted runs.
- **C source files:** `import c "lib/mathx.c" as mx` imports a plain `.c` file next to your source (its declarations come from
  libclang like a header's). Compiled, the file is `#include`d into the generated C, so no shared library or link step is
  needed; jitted, the same; in the interpreter and the REPL it is compiled in memory by TinyCC and its functions are called through
  libffi. In the REPL, a changed file is compiled again on the next input (live editing); its global variables start over.
  A `static` function in the file is callable compiled but not from the interpreter (TinyCC does not export it).
  The path is looked for next to the module whose `import c` it is (the program's own folder for the program), so a module in a folder can bring its C file.
  Every imported C file lands in one translation unit: two files that each define a `static` helper of the same name clash (a library with several sources
  gets one `all.c` that `#include`s them, as `vendor/monocypher/monocypher_all.c` does).
- `texelc run --interp FILE`: run a program in the interpreter, no C compiler needed. Same behaviour as the
  compiled program (`texelc same FILE` checks it). It calls C through libffi (pass `-l NAME` for libraries); see ARCHITECTURE.md for the limits.

- `texelc dbg FILE`: the interpreter under a debugger (break on lines or function entry, `step`, `next`, `finish`,
  `bt`, `locals`, `print EXPR`, post-mortem at aborts); also `:break` / `:debug on` in the REPL. `texelc debug FILE`: gdb on
  the compiled program with texel's source lines and printers for `str`/`array`. See `DEBUGGING.md`.
- `texelc lsp`: a language server (LSP over stdio) for editors: diagnostics, hover with the `##` docs, go to definition, outline,
  completion, signature help, formatting. It is `std/lsp` (the protocol) plus `selfhost/langserver.texel`. See `IDE.md`.

## Building

- `build.texel` is a texel program using `std/build`; `texelc build [step]` runs it (with no file named, in the directory that has one). No make/cmake language.

## Programs made of several files

- `import a/b` (a file next to this one) and `import std/math` (texel's own library, embedded in the
  compiler). The prelude (`Result`, `Option`, `Map`, `Set`, `map`, `filter`, `sort`...) is imported by every
  program, and a declaration of yours replaces a prelude one.
- Each module has its own names. When two modules define the same name (a type, function, variable or
  `_private` helper), each stays inside its module: write `import lib/a as a` and `a.name` to pick one. The plain
  name works when only one imported module has it, and is an error saying how to qualify it when several do. A variable of the same name as an imported module
  (a parameter, a local, a loop variable, a name a match binds) hides the module in its own function only; a variable at the top of the file hides it everywhere.
  (The compiler renames the clashing definitions to `module__name`; that is what C and a debugger see.)
- **Dependencies (`.txpm/deps.map`).** When a `.txpm/deps.map` is found in the folder of the program's main file or above it, `import NAME` and `import NAME/a/b` can name a `TEXEL_DEPS_MAP=FILE` names the map to read instead of searching for one (its roots count from the folder that holds its `.txpm` folder): a program installed with `txpm install -g` lives in the store, away from the map, and its launcher sets this.
  package: `NAME` alone loads the package's entry module (`<name>.texel`, or the file its `entry:` names), `NAME/a/b` loads `a/b.texel` under the package's import root
  (`source:`). The file is read by the compiler and written by `txpm`, never by hand (`apps/txpm`); it holds one line `NAME<TAB>ROOT<TAB>ENTRY` per name the project may
  import, and below a line `[ROOT]` the names that package's own files may import, so **the table is per package**: package A can mean `logger@1` by `logger` while package B means
  `logger@2`, and each sees its own. A folder that holds no such file is not changed in any way. Rules: a name that is both a dependency and a file or folder next to the
  importing module is an error (rename one of them); a path segment that starts with `_` cannot be imported from another package (`import logger/_sink`); two modules
  of one file name (`format` in two packages, or in two versions of one package) get a few characters of a hash of their place in their renamed C names, so they never share a name.
  Relative roots in the file are relative to the folder that holds `.txpm`. Tested by `tests/deps.sh` (two versions of one package side by side, compiled, interpreted and built in pieces).
- `std/utf8` (`decode`, `rune_count`, `runes`, `from_runes`, `valid`: text as code points; a bad byte reads as U+FFFD, never aborts),
  `std/random` (PCG32: `rng(seed)`, `r.below(n)`, `r.range(lo, hi)`, `r.next_float()`, `r.shuffle(xs)`, `clock_rng()`; the same seed gives the same
  numbers everywhere) and `std/json` (`parse(text)`: a `Result[Json, str]` whose error names the line and column; `stringify`, `pretty`, `get`, `at`,
  `as_str`/`as_num`/`as_bool`, `put`; `enum Json` with `Null, Bool, Num, Str, Arr, Obj`, so `Json.Num(1.0)` builds and `| Num(n) =>` matches). The
  JSON parser agrees with Python's `json` on 700 random and corrupted documents; numbers are doubles, nesting is limited to 200.
- `std/sha256` (SHA-256, FIPS 180-4, for when a hash has to stand for the data: a download, a file named by its content, a package's tree): `sha256_hex(data)` (64
  lowercase hex digits, what `sha256sum` prints), `sha256_raw(data)` (the 32 bytes) and, for data you do not want to hold whole, `sha256_stream()` with
  `h.update(piece)` and non-destructive `h.hex()` / `h.raw()`; `to_hex(raw)` turns raw bytes into hex. `@nogc` on raw pointers like `std/xxhash`, so `update`
  allocates nothing. Checked against Python's `hashlib` for every length from 0 to 200, every way to cut 300 bytes in two, the NIST vectors and a million
  `a`s, in all nine configurations (compiled with sanitizers, `--opt`, in pieces, interpreted).
- `std/http` (HTTP/1.1 client and server over `std/net`, `import std/http`; needs tasks, no wasm). **Client:** `get(url)`, `post(url, body, content_type)`, `request(method,
  url, headers, body, limit)` give a `Result[Response, str]` (`status`, `reason`, `headers`, `body`; `r.header("name")` ignores case); redirects are followed up to 5
  (301/302/303 become `GET`, 307/308 keep the method), bodies are cut off at `limit` bytes (64 MiB), `Content-Length`, chunked and until-close bodies work, a gzip
  body or an interim response is an error rather than garbage. `https://` runs `curl` (started without a shell, `GET` only). **Server:** `listen(port, host)` gives a
  `Server` and `server.serve(handler)` runs one task per connection (`handler: fn await(Request): Response`); `Request` has `method`, `path`, `query`, `headers`,
  `body`, `param(name)`; `text`, `html`, `redirect`, `not_found` and `reply(status, body, type)` build answers. The server is strict, because it faces strangers: a
  duplicate or conflicting `Content-Length`, a bare LF, an obsolete folded header, `Transfer-Encoding` with `Content-Length`, more than 100 headers or 64 KiB of
  them, a body over `max_body` (16 MiB) and a stalled client (408 after `read_ms`) are refused with the right status, and header values cannot carry a CR or LF.
  One request per connection, no keep-alive, no TLS server. Cross-checked against `curl` and Python's `http.client` and `http.server`; its tests use a server in
  the same program and raw sockets (18 malformed requests).
- `std/version` (versions and constraints: `parse(text)`, `compare`, constraint `>= 1.2 < 3` with the implicit cap, pre-releases, `newest(versions, constraint)`) and
  `std/treehash` (one hash for a whole folder: SHA-256 of the sorted `path sha256` lines of its files; `.git` is skipped by default and the list is a parameter;
  links and device files are errors). They were written for the package manager and are here because nothing in them is specific to it.
- `vendor/monocypher` (`import vendor/monocypher`): Ed25519 signatures (`ed25519_key_pair(seed)`, `ed25519_sign(secret, msg)`, `ed25519_verify(sig, msg, pub)`), BLAKE2b
  (`blake2b(data, size, key)`), X25519 key exchange (`x25519_public_key`, `x25519`), XChaCha20-Poly1305 (`aead_lock`, `aead_unlock`) and a constant-time
  `equal`. Byte strings are `str`, a wrong length is an error value, no `unsafe` at the call site. `vendor/` is the folder for wrappers over other people's C
  libraries that texel carries inside the compiler: the C files travel with it and are written once to `$TEXEL_CACHE/vendor/<name>-<hash>/` the first time a program
  imports the wrapper, so nothing has to be installed, and a module's `import c "x.c"` is looked for next to the module (an absolute folder works too). Checked
  against answers Monocypher did not make: RFC 8032 and OpenSSL for Ed25519, `hashlib` for BLAKE2b, OpenSSL for X25519, and an independent XChaCha20-Poly1305 that
  reproduces the tag of RFC 8439 section 2.8.2; every altered byte, key, nonce and associated datum is refused. Randomness is yours to bring (`std/random` is not
  secure).
- `std/yaml` (a restricted YAML reader for configuration files such as `package.yaml`): `parse(text)` gives a `Result[Yaml, str]` whose error says `yaml: <what>
  at line L, column C`; `enum Yaml` is `Str`, `List` or `Map`, read with `get(y, key)`, `at(y, i)`, `as_str`, `items`, `keys`, and `line_of(y, key)` /
  `item_line(y, i)`, the line each key or item was written on (so a tool can edit the file as text and keep its comments). **Every scalar is a string** (`1.10`,
  `no`, `0123` and `~` stay as written). It reads block mappings and lists (a list may sit at its key's indent, an item may be a mapping), plain and quoted
  strings, one-line flow lists of strings and `#` comments; it refuses tabs for indentation, anchors, tags, merge keys, block scalars, flow mappings, document
  markers, `: ` in a plain value and a repeated key, each with its own message. Checked against Ruby's Psych (`tests/yaml.sh`): documents generated in the
  subset read identically (600 compared by hand during development, 150 in the suite), and 3,000 randomly corrupted ones never crashed it and were never accepted when Psych
  refuses them or read differently (it is stricter than Psych on purpose, and the comparison found and fixed eight places where it was not).
- `std/xxhash` (very fast hashes that are **not cryptographic**: for comparing files, finding duplicates and keying tables, never for secrets or
  anything an attacker chooses): `xxh3_64(data, seed = 0)` (XXH3, the best on short input and the one to pick by default), `xxh64(data, seed = 0)` and
  `xxh32(data, seed = 0)`; for data you do not want to hold whole, `xxh3_stream(seed)`, `xxh64_stream(seed)` and `xxh32_stream(seed)` with `h.update(piece)`
  and a non-destructive `h.digest()`; and `hex64` / `hex32` (what `xxhsum` prints). `data` is a `str`, which holds any bytes. These are the reference
  algorithms (xxHash 0.8.5) and equal the reference C's output exactly: 903 XXH32/XXH64 hashes (lengths 0 to 300, three seeds) and 1,595 XXH3 hashes
  (lengths 0 to 300 and up to 16,385 bytes, four seeds and no seed), compiled and interpreted, and on PowerPC64 and s390x (big-endian), AArch64 and 32-bit
  x86, ARM and RISC-V under qemu. It is written the way a C programmer would write it, to be as fast as the reference: raw `u8*` pointers, `@nogc`
  functions (compiler-checked: no counted references, so no allocation and no counting), the running sums in locals or in a plain `struct` passed by
  pointer, and the streaming hashers' buffers as fixed raw blocks freed in `drop`. A word is read with one `memcpy` load, swapped on a big-endian CPU;
  the byte order is found by looking at how a 16-bit 1 is stored, so it is right in the interpreter, in the JIT and for every cross compiler, and the C
  compiler folds it into a constant (measured: no difference from choosing by tag). It is pure texel on purpose: the interpreter runs it as it is,
  where a C library would have to be built or embedded first. Speed on 64 MiB, best of five, on this machine,
  against the reference C built scalar (no SIMD, which is what texel's C is): XXH3 7 ms with clang and 10 ms with gcc, against 7 and 16; XXH64 6 ms
  against 6; XXH32 11 ms against 11. The streaming `update` allocates nothing. The interpreter does about 1 MiB per second. Not built: XXH128 and the
  custom-secret variants of XXH3.
- `std/date`: a UTC calendar in plain arithmetic, so the same everywhere (checked against Python's `datetime` on 2,398 timestamps, years 1 to 9999):
  `from_unix`/`to_unix`, `weekday`, `day_of_year`, `format(d, "%Y-%m-%d %H:%M:%S %a %b ...")`, `iso`, `parse_iso` (an `Option`), `unix_now`. No time zones yet.
- `std/markdown` and `std/markdown/html`: CommonMark 0.31.2 read into a tree (`markdown.parse(text)`: `Node` with `kind: Kind`, `text`, `kids`, `level`,
  `dest`... for Doc, Quote, List, Item, Paragraph, Heading, CodeBlock, HtmlBlock, Link, Image, Emph, Strong, Code, breaks and raw HTML) and written as HTML
  (`html.to_html(doc)`). **All 652 examples of the spec give the specified HTML** (`tests/commonmark.sh`: the examples are downloaded, not kept in the repository, as the
  spec's text is CC BY-SA), compiled with the sanitizers and the leak check and interpreted. `parse(text, refs: true)` is for doc comments: a `[name]` that no definition
  explains becomes a `Link` with `ref: "name"` instead of plain text. GitHub's tables (`Table`, `Row`, `Cell` with `info` the alignment), strikethrough (`Strike`) and task
  lists (`TaskBox`) are read too and pass the 12 examples of those extensions in GitHub's spec. Not yet: bare-URL links; named entities are a table of about 100 (the others
  stay as written); case folding of link labels covers Latin, Greek and Cyrillic. `std/markdown/md` (`to_md(doc)`) writes a tree as Markdown in one fixed style (`#` headings, `-` bullets, fenced code, escapes only where needed); reading its output gives a tree that is
  written as the same HTML for all CommonMark and GFM examples but one (three nested strong emphases inside a word). `std/markdown/tex` (`to_tex`, `to_tex_with(doc, Opts)`, `PREAMBLE`) writes the body of a LaTeX document using only `article` and `hyperref`; all 664 CommonMark and GFM
  examples compile together with `pdflatex` (`tests/latex.sh`). `std/markdown/man` (`to_man`, `to_man_with`) writes man(7) macros with no GNU extension (sections, lists, quotes, code, tables through `tbl`); the same 664 examples as one page give no
  message from `groff -ww` (`tests/man.sh`). `std/markdown/text` (`to_text`, `to_text_with(doc, Opts)`) writes terminal text: wrapped at a width, lists and quotes indented, tables with bars, optional styles. `std/terminal` has the ANSI styles
  (`bold`, `italic`, `underline`, `fg`, `rgb`, ...) plus `strip` and `width`, which look at text that already holds escapes. All three writers run clean under the sanitizers on every spec example.
- `std/cli`: command line programs. `cli("name")` with an indented block of `desc`, `alias`, `command("add <title> [notes...]")`, `opt(name, type, "-s", "--long", "help", default)`, `action()`, `preRun()` and `postRun()`; options and arguments are variables inside the blocks, `-h`/`--help` is generated, a mistake prints the usage and exits with status 2. It reads `args`, so `main` is `fn main(args)`. The `cli` macro only makes calls on `CliCommand`, which can be used by hand. See `docs/examples/15_cli_packages.texel` and `16_cli_git.texel`.
- `std/readline`: a line editor for prompts (movement, history, completion). `readline.Editor.new().read("> ")` gives `Input.Line(text)`, `Input.Interrupt` or `Input.Eof`; piped input is read line by line with no prompt.
- `std/repl`: a command shell. `repl("p2p> ")` takes the same block as `cli` plus `otherwise(line)`; `help`, `quit` and Tab completion come with it, and each command runs as a task, so one that `await`s leaves the prompt free, and what tasks print goes above the line being typed. Leaving cancels what still waits (with piped input it is run to the end). See `docs/examples/17_shell.texel`.
- `std/term`: raw mode and keys on Unix terminals and the Windows console; `decode_keys` turns bytes into `Key` values. `fd_is_tty(fd)` asks about one stream and
  `color_level(fd)` says how many colours it can show (0 none, 1 the 16, 2 the 256, 3 24-bit) by the rules of `terminal.level_for`: `NO_COLOR` set means 0
  (https://no-color.org), `FORCE_COLOR` (0 off, 1 to 3 at least that many, even on a pipe), a pipe or `TERM=dumb` mean 0, `COLORTERM=truecolor` or a Windows
  Terminal 3, a `TERM` ending in `256color` 2, any other `TERM` 1 (Windows: not run on a native console, only the rules are tested). **no-color.org:** `NO_COLOR` counts when
  it is present and not empty, whatever its value; and a command-line option may override it, so a CLI that has `--color always|never|auto` calls
  `color_level_mode(fd, mode)`: `never` is 0, `always` is at least 1 (NO_COLOR and the stream ignored), `auto` is `color_level`. texelc itself takes `--color` (and `--color=`) this way.
- `std/terminal` (`import std/terminal`): text styles as ANSI escapes, small and with no terminal code in it (a program that bolds one word links 18 KB):
  `bold`, `dim`, `italic`, `underline`, `strike`, `reverse` (the "highlight"), `fg(RED, s)`/`bg(...)` for the 16 colours, `fg256`/`bg256` for the 256-colour
  palette, `rgb`/`bg_rgb` for 24 bits, `strip` and `width` for text that already holds escapes. For a terminal that cannot show 24 bits: `rgb_to_256(r, g, b)` and
  `rgb_to_16(r, g, b)` give the nearest palette colour (by distance in RGB, the lower number on a tie; the 16 are measured against xterm's palette, which a theme may
  change) and `fg_for(level, r, g, b, s)` / `bg_for(...)` pick the best form for a level, so one call serves every terminal. The conversions agree with a brute-force
  search in Python on 72,000 colours (`tests/texelc/std_terminal_convert.texel`). Styles nest and never leak past their text. Whether to use them
  is `term.color_level`'s answer, not this module's. texelc paints its own errors this way (`diag.paint`: severity bold and red or yellow, the arrow and the gutter
  blue, the carets in the severity's colour) when standard error is a terminal that shows colour, `NO_COLOR` is not set or `FORCE_COLOR` is; the text under the escapes
  is the same, which `tests/color.sh` checks. The REPL does the same: its errors are painted and its prompt `texel>` is bold green (`...>` dim) at a terminal, and the line editor still puts the cursor right because it measures the
  prompt without its escapes. Not done yet: themes, ascii-art styling, the debugger's prompt.
- `std/colors`: a `Color` is three bytes (`r`, `g`, `b`). `parse` reads `#rgb`, `#rrggbb` and the sixteen basic CSS names (an `Option`), `hex`, `name`, `to_int`/`from_int`, `rgb` (clamps), `mix(a, b, t)`, `luminance` and `contrast` (black or white). It knows nothing of terminals or stylesheets: `std/terminal` has the escape codes.
- `std/str` (text helpers and `StringBuilder`) and `std/os` (`run`, `capture`, `getenv`, `process_id`, `exit`; files are `std/fs` and
  file names `std/path`: the old `read_file`, `write_file`, `file_exists`, `remove_file`, `join_path`, `base_name`, `dir_name`, `extension` and
  `without_extension` left `std/os`, and `fs.read_file` gives an `IoError`, so its text is `fs.message(e)`) are written in texel; strings also compare with `<`, `>` by bytes, and `str_slice(s, lo, hi)` copies part of one.
- `std/testing`: what a test program needs: `exec(cmd)` runs a shell command and gives `Output { out, err, code }` (stdout, stderr and the exit status apart),
  `shell_quote`, `with_env`, and `Suite` (`check(name, ok, detail)`, `finish()` prints "all N checks pass" or the failures and gives the exit status). The runners in
  `tests/` and `selfhost/` are written with it.
- `std/path`: file names as text, nothing touched on disk, the same on every backend. `join_path`, `clean_path` (lexical: `a/./b/../c` is `a/c`),
  `parent_dir`, `file_name`, `extension`, `file_stem`, `with_extension`, `path_parts`, `is_absolute`. The separator is `/`; a trailing one is ignored.
  On Windows a drive (`C:/x`, `C:x`) or share (`//srv/share/x`) starts a path and is not an element, and `\` is read as `/`.
- `std/fs`: files and directories, errors as values (`Result[T, IoError]`; `IoError` has a portable `kind`, the OS `code`, the `op` and the `path`).
  Paths are UTF-8 `str` on every system (converted to UTF-16 only inside the Windows calls). The calls are the same on POSIX and Windows:
  - `read_file`, `write_file`, `append_file`, `write_file_atomic` (writes a temp file, syncs, then renames over the target: readers see the old file or the new one);
  - `open(path, "r"|"w"|"a"|"x"|"r+")` gives a `File` (always binary, 64-bit offsets): `read(max)`, `read_all`, `write`, `seek(offset, Whence)`, `size`, `sync`, `close`, and `read_into(buf, max)` (inside `unsafe`: fills a buffer you own and
    gives the byte count, 0 at the end; no allocation, no copy), plus `stdin()`, `stdout()` and `stderr()`, files on descriptors 0, 1 and 2 that stay open when dropped or closed;
    a `File` closes itself when it is dropped. **A handle stays open as long as its value is alive** (a `match open(...)` keeps its result to the end of the
    enclosing block): `close()` it when Windows must be able to delete the file afterwards;
  - `stat`, `lstat` (a link is described, not followed), `exists`, `is_file`, `is_dir`; `FileInfo` has `kind`, `size`, `mtime_ns` and `mode`
    (on Windows only the read-only bit is real: the exact permission bits are POSIX); `set_mode`;
  - `list_dir` (sorted by name as bytes, no `.` and `..`), `make_dir`, `make_dir_all`, `remove_file`, `remove_dir`, `remove_all` (never follows a link),
    `rename` (replaces a file), `copy_file`, `current_dir`, `set_current_dir`, `temp_dir`, `make_temp_dir`.
  - Checked against Python on a real tree (`tests/fs_python.sh`) and with a file past 2 GiB, 3,000 open-and-drop cycles, non-ASCII names and
    symbolic link loops, on every backend and under mingw/wine. Not done: async files, locks, memory maps, change watching, wasm.

## Targets

- **Native** (Linux tested; macOS and FreeBSD built but not run, see below): `texelc run|build FILE`, any C11 compiler (`--cc`, or `$CC`).
- **Other CPUs and systems through `zig cc`** (`tests/cross.sh`, opt in with `TEXEL_CROSS=1`, about 20 minutes for the whole corpus): a C compiler that is a script named `zig-cc-TARGET`
  (`exec zig cc -target TARGET "$@"`; the test runner writes them into `build/cross/`) tells texelc the target: the `macos`, `freebsd`, `linux` tags, the CPU tag (`aarch64`, `arm`, `x86`, `bits32`),
  and **the C headers of `import c` are read for that target** (libclang with `--target` and zig's own header directories), so imported structs and `off_t`/`mode_t` have the target's layout.
  Run under qemu-user: aarch64, 32-bit arm, riscv64, big-endian powerpc64 and s390x, and 32-bit x86 (static musl); only built (they cannot run here): macOS and FreeBSD on x86_64 and aarch64.
  Programs that import a C header are skipped there (their libraries are this machine's). `# needs: lp64` and `# needs: little-endian` keep a test off the 32-bit and big-endian targets.
  It found, and this build fixes: `FILE*` and `DIR*` were written as glibc's `struct _IO_FILE*` and `struct __dirstream*` (the typedef name is kept now), `std/fs` cast file offsets to `long` and
  modes to `unsigned` (they are `off_t` and `mode_t`: 64 bits on 32-bit systems, 16 bits on macOS and FreeBSD), and macOS declares `mkdtemp` in `<unistd.h>`. macOS cannot be run on this hardware at all; `usize` constants are checked as 64-bit by the compiler even when the C compiler builds for 32-bit.
- **WebAssembly:** `--target wasm` uses `emcc` (on the PATH, or under `$EMSDK`) and runs the result with `node`; `-o app.html` or `-o app.js` picks
  what emscripten writes. The program is the same C, with the `wasm` and `wasm32` tags set (32-bit `size_t`, no `threads`, no `posix`). Memory grows as needed, the stack is 5 MB and the exit status is kept. `std/fs`,
  sockets and anything built on them (`std/cli`) do not work there yet. `TEXEL_WASM=1 bash tests/run.sh` runs the test programs on wasm32 under
  node.
- **FreeBSD, really run** (`tests/freebsd.sh`, opt in, about 6 minutes, needs qemu with KVM, genisoimage, xz and zig): texelc compiles each program to C for FreeBSD (a `zig-cc-x86_64-freebsd`
  stand-in reads FreeBSD's headers, so `O_EXCL` and the `freebsd` tag are right), the C files go on an ISO, a FreeBSD 15.2 virtual machine (image downloaded once into `~/.cache/texel-vm/freebsd`,
  checked against FreeBSD's SHA256) builds them with its own `cc` and runs them, and the results come back over the serial console (base64, so UTF-8 survives) and are compared with the
  `# expect:` lines. 209 programs; all pass (programs that import a C header or are Windows-only are left out). `--only NAME ...`, `--limit N` and `--keep` (keep the console log) help when a
  program fails.
- **Windows:** `--target windows` (mingw-w64, run under wine in the tests). Native Windows and the other platforms are untested.
- **Continuous integration** (`.github/workflows/ci.yml`): every push builds the compiler from the seed and runs the quick suite on Ubuntu (gcc and clang),
  the programs under mingw/wine and under emscripten/node, and builds the seed and runs a program, compiled and interpreted, on macOS and FreeBSD; a nightly
  job runs the whole suite. The Windows, wasm, macOS and FreeBSD jobs are new: written, never run (`continue-on-error` until they pass once).

## Memory tools

- `@nogc fn f(...)`: the compiler rejects the function if it copies, creates or drops counted references (or calls
  something that does). Cheap to use in hot loops and interrupt handlers; C has no equivalent.
- `fn drop(self)` in a class: runs when the last reference goes (C++ destructor, Python `__del__` that is reliable).
- `Arena`: `arena.alloc(T, n)`; one block, freed all at once.
- `own[T]` / `box(v)`: a heap value with one owner, moved instead of copied, freed at scope end (C: `malloc` + a
  `free` you must not forget or repeat; Rust: `Box<T>`). Use-after-move is a compile error.
- `fn f(var n: int)`: the caller's variable is passed by address and `f` can change it (C: pointer parameter, `&`/`*` implicit).
- A function whose first parameter is named `self` is a method of that type: after `fn shout(self: str): str`, both
  `"hi".shout()` and `shout("hi")` work. Any other function is called only as `f(x)`. A class's own method wins, and a
  `lines(n: int)` of yours does not hide `"a\nb".lines()`.
- `import std/gc`, then `collect_cycles()`: free the objects that only refer to each other (a parent with a strong link to its child and the child back); returns how many. The runtime
  also does it by itself; `weak[T]` still frees sooner. `--no-cycles` turns the collector off. (Python's `gc.collect()`; C: you free them yourself.)
- `texelc run --safe FILE` (also `build`): the sanitizers (address, undefined behaviour), the leak check with allocation sites and the IR rules in one
  switch, and one line at the end saying what ran. With `--interp` it checks memory from `alloc` instead of using the sanitizers. Bounds, null,
  overflow and cast checks are on without it. (C: `-fsanitize=address,undefined` plus valgrind, and nothing ties them together.)
- `texelc check --unsafe-report FILE`: lists every `unsafe` block with the function it is in; `--all` includes `std/`. The places to audit, in one command.

## Memory, in one paragraph

Classes, strings, arrays and closures are reference counted (not atomic: an object belongs to one thread, see Threads). Values
that you pass to a function are borrowed, values it returns are owned, and the compiler inserts
the retain/release code. Cycles leak unless you use `weak[T]`; `-DTX_LEAKCHECK` reports what leaked
at exit. Raw memory (`alloc`/`free`/pointers) is never scanned or counted and only works inside
`unsafe`. `own T` (a unique owner, no count), `@nogc` functions and arenas exist (see Memory in DESIGN.md); pluggable
memory profiles are planned.
