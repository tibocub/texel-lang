# Goose: what Texel can take, how, and what blocks the rest (2026-12-29)

Goose `6a4acbf2` (2026-12-21), built here; its spec, tutorial and implementation notes, and small programs run through it.

## Where its speed and feel come from
1. **Data lives inline.** A struct holds its strings and lists inside itself; an array of them is one block.
2. **Nothing is freed one by one.** Each growable value sits alone on top of a reserved region and never moves; leaving the
   scope resets a pointer.
3. **A compile-time lifetime checker** makes that safe without annotations.

Only 3 is hard to port. Much of 1 and part of 2 work without it.

## Measured
4,000,000 records built and summed, each with a short name made at run time. Best of 5, `-O2`, x86-64, a loaded machine.

|                                          | seconds | peak memory |
|------------------------------------------|---------|-------------|
| Goose, name inline (`u8[..16]`)          | 0.12    | 8 MB        |
| Texel today, name is a `str`             | 0.52    | 27 MB       |
| Texel, name is a literal (no allocation) | 0.08    | 9 MB        |

One program, chosen to show allocation cost. The literal row suggests the gap is the allocations, not the generated code.

**Since built (inline arrays and `str[..N]`):** the same program with `name: str[..16]` takes 0.13 s and 9 MB.

**Also built:** `flat struct` (`to_bytes` / `from_bytes`), and formatting without `printf` for integers (2 million
`"#{i},#{r};"` lines: 0.41 s before, 0.11 s after, `snprintf` in C 0.23 s). Measured and left alone: local growable
arrays (200,000 short-lived arrays of 200: `array[int]` 0.17 s, `int[..256]` 0.13 s, C 0.06 s).

## Take
| Idea                                                                | What you write (sketch)            | Needs the checker         | Size       | Verdict                    |
|---------------------------------------------------------------------|------------------------------------|---------------------------|------------|----------------------------|
| Inline arrays of fixed length and of fixed capacity, inline strings | `grid: int[64]`, `name: str[..16]` | no: they are plain values | medium     | **first**                  |
| Drop bounds checks proven by a loop or an `assert(a.len == W)`      | nothing new                        | no                        | medium     | yes                        |
| `append`, `reserve`, formatting into a buffer                       | methods                            | no                        | small      | yes                        |
| Inline a lambda that does not escape                                | nothing new                        | no                        | medium     | later                      |
| Flat data to bytes and back, verified                               | a library                          | no                        | medium     | after inline arrays        |
| Local growable arrays that never move, freed with the scope         | `local out: int[..]`               | a small local rule, below | large      | measure first              |
| Growable or variable-size values packed inside arrays               | `Order[>..]`                       | mostly                    | large      | no: they cannot be indexed |
| Parallel loops                                                      |                                    |                           |            | with the threads design    |
| The lifetime checker itself, `return from`                          |                                    |                           | very large | no                         |

### The small local rule (a proposal, not designed)
A `local` array cannot be stored or returned, and is lent only as `ref` or `var`, which Texel already forbids storing. Each
function is then checked alone, from signatures. You lose what Goose allows: keeping views of it in other containers, and
returning it. Whether it beats a counted array by enough is unknown: an array already costs one allocation, not one per item.

## What blocks the full model
Seen by running it:

| Texel does this                                                  | Goose                                                                       |
|------------------------------------------------------------------|-----------------------------------------------------------------------------|
| store a function or closure in a field                           | "function value types are compile-time only and cannot be stored"           |
| an array of structs that each own a growable array               | "array elements may not be resizable"                                       |
| two growable fields in one struct                                | only as a `root struct`, which cannot be passed by value or put in an array |
| a recursive function with a growable local alive across the call | rejected                                                                    |
| index an array of variable-size records                          | rejected; only iteration                                                    |
| detect a freed pool slot                                         | no: the old reference reads the new value (Texel's pools stop the program)  |

Behind them:
- **The checker needs the whole program.** A function is re-checked and re-compiled for each combination of where its
  references come from. That works against `texelc build --units`, the REPL, and stored or dynamic calls.
- **Size.** Goose's type checker is about 26,800 non-blank lines of C++; all of Texel's `check.texel` is about 7,200.
- **Tasks.** Regions are used strictly as a stack. Tasks that interleave would need regions each (my reasoning, not tried).

**Not blockers:** C11 output ran under gcc, clang and MinGW/wine (`-std=c99` fails on `aligned_alloc`). On WebAssembly the
default 2 GB reservation aborts with out-of-memory, but `-DGS_STACK_RESERVE` of 1 or 64 MB ran, with that as the capacity.
An interpreter is not the obstacle either: the checks happen when compiling.

Not looked at: macOS, TinyCC, SIMD, coroutines, packages.
