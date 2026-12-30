# Arrays and speed: what else to take from Goose and LuaJIT

Ideas, not built. Aim: Texel's C as fast as C, then a reasonable interpreter and JIT. Measurements are in `bench/threads/README.md`.
Goose's side is from its tutorial (`~/Code/goose/docs/tutorial.md`, sections 3 to 17); its speed figures are its own.

## Goose's array family

| Goose     | Meaning                                      | Texel today                     | Worth taking?                                                           |
|-----------|----------------------------------------------|---------------------------------|-------------------------------------------------------------------------|
| `T[k]`    | fixed size, stored inline                    | none (only C imports have them) | **yes**: C has it; no allocation, plain data, can cross threads cheaply |
| `T[..k]`  | holds up to `k`, stored inline, has a length | none                            | **yes**: small names and lists inside structs; full aborts              |
| `T[]`     | built once, then fixed length                | `array[T]`                      | little: a promise not to grow would let checks be hoisted               |
| `T[>..]`  | grows without moving, so references survive  | `array[T]` moves when it grows  | only with reserved memory (`REGIONS.md`), not ISO C                     |
| `T[>..<]` | grows and shrinks                            | `array[T]`                      | no: that is what `array` does                                           |
| `T[:]`    | view                                         | `slice[T]` (counted)            | already there                                                           |

## Operations

| Idea                                          | From                                            | Texel today                                             | Note                                                  |
|-----------------------------------------------|-------------------------------------------------|---------------------------------------------------------|-------------------------------------------------------|
| `a.append(other)`, `text.append("..")`        | Goose, LuaJIT `buf:put`                         | `extend(a, b)`; `StringBuilder.add` pushes byte by byte | one copy of the whole block; cheap to do              |
| `a.reserve(n)`, then fill                     | LuaJIT `reserve`/`commit`                       | none                                                    | avoids regrowth; lets C read straight into an array   |
| `format(out, ...)` into a buffer              | Goose, LuaJIT `buf:putf`                        | interpolation makes a new `str`                         | no temporary per piece                                |
| `push` returns a reference to the new element | Goose `.=`                                      | returns nothing                                         | unsafe while arrays move; returning the index is safe |
| build a returned value in place               | Goose                                           | a counted array is already returned without copying     | nothing to do                                         |
| `split` gives views into the text             | Goose                                           | check what `std/str` allocates                          | measure first                                         |
| save and load as bytes, verified              | Goose `to_bytes`, LuaJIT `string.buffer` encode | JSON                                                    | a later library; also a way to send between threads   |

## What matters most for speed

In order of what the measurements show:

1. **The NULL check on raw pointer reads** (6x on the filter). Options: keep the check and have the compiler do it once before a loop
   where the pointer cannot change; or use `-fno-delete-null-pointer-checks` and let the crash handler report it (tried on the NULL test
   at `-O1` and `-O3`; loses the line number; gcc and Clang only).
2. **Bounds checks in loops** (safe code is 12x slower than C here). Goose removes them when it can prove the index in range, and an
   `assert(a.len == W)` before the loop gives it what it needs; `goose check --stats` says how many are left. Texel could check a whole
   range once before the loop, and report what it could not.
3. **Checked `int` arithmetic** blocks vectorization. The same range proof covers index arithmetic. Meanwhile `usize` indexes help.
4. **Copying arrays of plain data with `memcpy`**, for threads and `append`.
5. **`restrict` in the generated C** where the compiler knows two arrays differ: matters for threaded loops in C (311 ms against 41).

LuaJIT: its speed with FFI types comes from removing checks and unboxing inside compiled traces (`lj_opt_*.c`). For Texel's own JIT that
is the model; for the C backend, gcc and Clang do it once the generated code lets them.
