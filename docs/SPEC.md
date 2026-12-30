# Texel language specification (in progress)

This is the precise description of how the language behaves, one topic at a time. `FEATURES.md` says what exists; this file says exactly how it works and
why. Where texel does what C does, the text says "as in C11 §x" and does not repeat the rule. C11 means ISO/IEC 9899:2011.

**Status marks.** *Tested* means the behaviour was checked with a small program on the compiled, interpreted and jitted backends (December 2026).
*Decided* means we agreed on it. Decisions 1 to 3 below were taken and built on 24 December 2026. *Gap* means a limit we found that is not decided.

Topics so far: 1 names and mutability, 2 scope, 3 visibility, 4 closures. Next: values and conversions, strings, errors, classes and inheritance, modules, concurrency.

## 1. Names: `let`, `var`, `const`

| Form                    | Meaning                                                                      | In C                                                    |
|-------------------------|------------------------------------------------------------------------------|---------------------------------------------------------|
| `let x = e`             | a local that can never be assigned again                                     | a local variable the compiler refuses to let you assign |
| `var x = e`             | a local that can be assigned                                                 | a local variable                                        |
| `const X = e`           | a top-level constant; `e` must be known at compile time (`comp e` forces it) | `static const`, or a literal folded in                  |
| `var g = e` (top level) | a global variable; `e` must be a constant expression                         | a global with a static initialiser                      |

- The type is written after a colon (`var n: int = 0`) or inferred from the initialiser. A `var` or `let` with neither is an error.
- *Tested:* `let n = 1` then `n = 2` is the error "cannot assign to `n`, which is not mutable".
- **What `let` freezes.** A `let` freezes the **binding and the value it holds**, as deep as the value is stored inside the variable:
  - a number, `str`, or **struct**: the whole value, so `let p = P(x: 1)` then `p.x = 2` is an error (*Tested*);
  - a **class** or **array**: only the reference. The object is shared, so `let c = C.new(x: 1)` then `c.x = 2` works (*Tested*), and so does `a.push(3)` on a `let` array.
  This is the same split as C's `const T x` (frozen value) against `T *const p` (frozen pointer, mutable target), with the rule that structs are values and classes are pointers.
- A top-level `var` starts as a constant (a number, a string, `true` or `false`). Starting it with a call is an error that says so (*Tested*: `error_global_computed`); set the real value at the start of `main`.
  Run-time initialisation order between modules would need a rule, and C has none to refer to (static initialisers are constants, C11 §6.7.9p4).
- Unused locals are not an error today.

## 2. Scope

- Block scope, as in C11 §6.2.1: a name is visible from its declaration to the end of its block. Blocks are the indented bodies of `fn`, `if`, `else`, `for`, `while`,
  `match` arms, and `do`.
- **A name may not be declared twice in the same block**, parameters included (*Tested*: "`n` is already declared in this scope"). This is stricter than C, where
  redeclaration in the same scope is also an error; the point to remember is that a function's parameters and the top level of its body are one block.
- **An inner block may shadow** an outer name (*Tested*: `let n = 1`, then inside an `if` `let n = 2` prints 2, and after the `if` `n` is 1 again). As in C11 §6.2.1p4.
- Top-level functions are visible in the whole module, before and after their declaration, so no forward declarations are needed (*Tested*).

## 3. Visibility

- A name starting with `_` is **private to its file**; every other top-level name is public. A use from another module is a compile error:
  "`_helper` is private to module `lib.texel`" (*Tested*). Texel's own std library follows this rule (`std/fs` has `_sys_*` functions).
- Applies to functions, types, constants, variables **and fields** (*Tested* for each; `error_field_private_read`, `_write`, `_literal`). A field `_x` can be used only in the file that declares its struct or class (reads, writes and `Type(_x: v)`); tuple members (`_0`) stay public. The check goes by the name of the field, so a field of the same name in another file does not hide a use from this one.
- Imports are namespaced: `import lib` gives `lib.api()`. Names do not leak into the importing file.
- `@export` puts a function into the C interface of a library: it is the **only** way a name becomes a C symbol visible outside the program.
- In the generated C, user names get a prefix (`u_main`, `u_fib`) so they cannot clash with C library names; `texelc emit-c` shows the result.

## 4. Closures

A closure is written `fn(params) body` (one expression) or `fn(params)` followed by an indented block. It is **not** a pointer to a function: it is a counted object
holding code and **the variables it uses, copied when the closure is made**. In C: a struct of the captured values plus a function pointer taking that struct.

**Capture rules (*Tested*, identical compiled and interpreted):**
1. **Capture is by copy, at creation.** `var n = 1`, `let f = fn() n`, `n = 5`, then `f()` is 1 and `n` is 5.
2. **What the copy is depends on the type.** A number or struct: the value is copied (a later change to the struct is not seen by the closure).
   A class, array, `str`, or another closure: the **reference** is copied and the object's reference count goes up, so the object is shared (`b.v = 9` after
   the closure is made is seen by it; `a.push(3)` too).
3. **A captured name cannot be assigned inside the closure.** `var n = 1`, `fn() n = n + 1` is the error "cannot assign to `n`: a closure works on a copy of what it captures" (*Tested*).
   It would change a private copy that nobody can read, so it is refused.
4. **To share changing state, put it in a class or an array.** `class Counter` with a field, or `let c = [0]` and `c[0] += 1` inside the closure (*Tested*: two calls print `1 2`): the closure and the outside both hold the same object.
5. **The closure keeps captured objects alive** until the closure itself is released. Because a closure that holds an object which holds the closure is a reference cycle,
   use `weak[T]` for the back reference (see CYCLES.md).
6. **Lifetime is automatic.** A closure can be returned from the function that made it (`fn make_adder(k: int): fn(int): int` returns `fn(x: int) x + k`); nothing refers to the dead stack frame, because
   everything was copied (*Tested* in `docs/examples/12_closures_collections.texel`).
7. **A lambda that captures nothing** converts to `fnptr(...)`, a plain C function pointer, for C callbacks and `spawn_thread`. One that captures is an error naming the captured variable.

**Written result type and `return` (built, *Tested* in `syntax_lambda_ret`):** `fn(a: int): int a * 2`; a block body may `return` once the type is known (written, or given by where the function is passed or stored). A `return` with a value where the type is not known is an error that says to write it. A lambda still cannot call itself by name; use a nested `fn` for that.

**Other limits:**
- Capture by reference (JavaScript, Go, Swift, Python all capture variables, not values) is **not** offered. C++ makes you choose (`[=]`, `[&]`); Rust makes you write `move`. Texel's choice is
  the copy, because the generated C stays a struct of values with no pointers into stack frames. The price is rule 4: a counter needs a box.

## 5. Where texel equals C and where it does not

Equal to C11 (not repeated): `&&`, `||`, `?:` short circuit (§6.5.13, §6.5.14, §6.5.15); struct layout and alignment (§6.7.2.1) for imported and generated structs;
pointer arithmetic inside `unsafe`; the meaning of `<<`, `>>`, `&`, `|`, `^` on unsigned types. (Texel uses the C compiler's own `double` and `float`, so their behaviour is the target's.)

Different on purpose (details in FEATURES.md): signed overflow, bad shifts, division by zero and out-of-range array index abort the program instead of being undefined; no implicit conversions between numeric types;
operands run left to right; a condition must be a bool, number, pointer or nullable class.

## 6. Decisions this file needs from you
1. **Keep capture-by-copy** and fix the message (say "`n` is copied into the closure; assign to a box instead")? Or add an explicit by-reference form such as `fn[&n]`? My recommendation: keep the copy and fix the message, because it is the only rule that matches the C the compiler writes.
2. **Allow `return` in block lambdas and a written result type** (`fn(a: int): int`)? It removes both gaps in section 4 and costs a few parser lines. Recommended.
3. **Top-level `var` with a run-time initialiser**: forbid it with a clear message (my recommendation, as C does), or run initialisers in dependency order at start-up.
