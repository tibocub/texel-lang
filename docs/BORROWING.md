# What to take from other languages next

Regions are deferred (`REGIONS.md`). This lists smaller ideas that keep counted memory as it is. How texel behaves was tested on
2026-12-26 with `build/texelc`. C3's contracts and Checked C were read from their pages or wiki; what is said about other languages is from
memory. `SURVEY.md` has the earlier language-by-language pass.

## 1. What texel already stops

Division by zero, `INT_MIN / -1`, oversized shifts, float-to-int overflow, array bounds, signed overflow, lossy `as`, mixed signed and
unsigned comparison, a missing `match` case, a variable without a value, `if a = b`. That covers much of CERT C's integer and array advice.

## 2. Holes found (do these first)

All five are built (2: `c_str` stops on a NUL byte and `s.ptr` gives the raw bytes; 3: literal, checked formats and plain literals).

| # | Today                                                                              | From              | Change                                                                                     | Checked      |
|---|------------------------------------------------------------------------------------|-------------------|--------------------------------------------------------------------------------------------|--------------|
| 1 | deep recursion in compiled code segfaults (the interpreter reports it)             | CERT MEM05        | a stack overflow message, through a small platform layer                                   | run time     |
| 2 | `c_str("ab\0cd")` silently gives C the text `ab`                                   | CERT STR          | abort, or make the loss explicit                                                           | run time     |
| 3 | `printf(c_str(user_text))` prints memory; `printf("%s", 5)` segfaults              | CERT FIO30, EXP47 | for printf-like C functions, require a literal format and check the arguments              | compile time |
| 4 | a NULL from C read in `unsafe` segfaults with no message                           | CERT EXP34        | NULL check on raw pointer reads; C leaves it undefined, which we never rely on             | run time     |
| 5 | a failed `remove()` is silently ignored (C calls are exempt from `ignored-result`) | CERT ERR33        | a warning for a list of functions whose result matters (`fclose`, `fwrite`, `remove`, ...) | compile time |

2 to 5 are at the C boundary. All but 1 and 4 happen before or inside the call, so the three backends behave alike.

## 3. Features worth taking

| #  | Feature                                                                                  | From              | What it prevents                                                                 | Size   |
|----|------------------------------------------------------------------------------------------|-------------------|----------------------------------------------------------------------------------|--------|
| 6  | `distinct` types: `type UserId = distinct int`                                           | Nim, Odin         | passing one id or unit where another is meant                                    | medium |
| 7  | range types: `type Percent = int in 0..=100`                                             | Nim, Ada          | out-of-range values, checked where they are made                                 | medium |
| 8  | contracts: `require` and `ensure` on a function                                          | C3, Ada           | wrong arguments, reported at the caller; a constant violation is a compile error | medium |
| 9  | bounds-safe C imports: declare that `(p, n)` is one array, then pass an `array` or `str` | Checked C         | a length that disagrees with its buffer, with no `unsafe` pointer                | medium |
| 10 | warnings: shadowed variable, unused parameter, `==` on floats                            | C compilers, CERT | silent mistakes                                                                  | small  |
| 11 | `errdefer`                                                                               | Zig               | leaking a manual allocation on the error path                                    | small  |
| 12 | send an object to a thread without copying when nothing else refers to it                | Pony, Nim         | the copy cost that pushes people to shared memory                                | large  |

Contracts must be checked in every build. C3 checks them in safe mode only, and otherwise a violated one is undefined behaviour.

## 4. Not taking

Reference capabilities (Pony) and borrow rules (regions): too much to learn for prototyping. Checked C's pointer kinds: `array` and `slice`
already carry their length. C3's temporary pool: its FAQ describes nothing that catches use after the pool ends.

## 5. Order

Built: 1 to 6 and 8 to 11. 7 (range types) is skipped, since `require` covers most of it. 12 is planned in `CONCURRENCY.md`.

1 to 5, then 10, then 9 (it removes `unsafe` code), then 6 to 8, 11, 12.

## Sources

- <https://c3-lang.org/language-common/contracts/>, <https://c3-lang.org/faq/>
- <https://github.com/checkedc/checkedc/wiki/New-pointer-and-array-types>, <https://github.com/checkedc/checkedc-fork/wiki/Bounds-declarations>
- <https://cmu-sei.github.io/secure-coding-standards/sei-cert-c-coding-standard/rules> (rule numbers from memory)
