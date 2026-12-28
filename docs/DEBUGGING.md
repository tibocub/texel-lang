# Debugging texel programs

Three tools, from the same compiler:

|                            | what runs                              | use it for                                                                                                                                         |
|----------------------------|----------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|
| `texelc dbg FILE`           | the interpreter, under a prompt        | stepping, looking at texel values, trying expressions in the middle of a run; same on every platform                                               |
| REPL `:break`, `:debug on` | the interpreter, inside a REPL session | stopping in a function you are experimenting with, or looking around after an abort                                                                |
| `texelc debug FILE`         | the compiled program, under **gdb**    | what the C compiler really made: optimiser-free build (`-O0 -g`), your `.texel` lines through `#line`, `str` and `array` printed as text and lists |

For memory problems on the compiled program: `texelc run --sanitize FILE` (ASan/UBSan) and `valgrind` work on `texelc build` output as usual.

## `texelc dbg FILE`

```
$ texelc dbg examples/fib.texel
texel debugger: `help` lists the commands; `run` starts the program, `start` stops at the first line of main
(txdb) break fib          # a function (stops on entering it), or a line: `break 8`, `break file.texel:8`
(txdb) run
[function breakpoint] fib at fib.texel:6
    6 |   if n < 2
(txdb) print n * 10       # any expression, checked and run in the selected call
30
(txdb) print n = 5        # and assignments: the program goes on with n = 5
(txdb) bt                 # up, down, frame N pick the call you look at
(txdb) locals
(txdb) next | step | finish | continue
```

- `print` shows structs, classes, arrays, enums and strings the way the debugger knows them (`P(x: 3, y: 4)`,
  `[1, 2, 3]`). It can call your functions (`print fib(5)`) but cannot create a closure (`fn(x) ...`).
- When the program aborts (a failed bounds check, overflow, `panic`), the debugger stops *at the abort* with the
  stack intact, so you can `bt`, `locals` and `print` before it ends; `continue` lets the abort go on.
- Commands come from standard input, so a session can be scripted: `printf 'break 8\nrun\nlocals\n' | texelc dbg f.texel`
  (`tests/debug.sh` does that).
- `-l NAME` loads C libraries as for `texelc run --interp`.

## In the REPL

`:break NAME` stops whenever that function is entered; `:breaks`, `:delete`; `:debug on` stops at an abort instead of
only reporting it. At a stop the same prompt appears (`bt`, `locals`, `print`, `step`, `continue`, `quit`); `quit`
returns to the REPL. In the REPL, `print` sees the declarations of the session *before* the input that is running.

## `texelc debug FILE`

Builds with `-g -O0`, then starts gdb on it with a temporary breakpoint at the start of `main`. Break on texel lines
(`break file.texel:12`), print texel values (`info locals`, `print xs` shows `array[3] = {1, 2, 3}`, `print name`
shows `"texel"`). Variables named `tx_t1`... are compiler temporaries. Pass the source directory to gdb is automatic.
The printers live in `runtime/texel-gdb.py` (`source` it to use gdb directly on a build made with `texelc build --keep-c`).

## Finding what is slow (`--stats`, `prof`, `--time`)

Numbers first, then the tool that says where: see `BENCHMARKS.md` for what things cost.

- `texelc run --stats FILE` counts what the program makes the runtime do and prints it when the program ends: objects made (and how many
  are strings), retains, releases, frees, `alloc()` calls, array growths, checked arithmetic operations, bounds checks. A program with
  1.9 million retains for 1.9 million bytes of text is retaining per byte. It works compiled and with `--jit` (the C is built with
  `-DTX_STATS`; nothing is counted otherwise). With `--interp` it prints a **profile** instead: for each function the calls, the time in
  the function itself, the time with its callees, and the IR nodes it ran, then the same object counts. (Timing each call costs about as
  much as a small function, so read the shares, not the digits.)
- `texelc prof FILE [args]` builds with `-O2 -g` and runs Linux `perf` on it: where the time goes **by library** (your program, libc),
  **by function** (`fib`, `Account.deposit`; `tx_*` is the runtime) and **by source line** (your `.texel` lines). Self time only; call
  graphs need `kernel.perf_event_paranoid` lowered. `--keep-c` keeps `perf.data` for `perf annotate`.
- `texelc build --time FILE` prints how long each phase of the compiler took (read and parse, macros, type check, optimize with `--opt`, emit C, the C compiler).

## Measuring time and memory (`--measure`)

`texelc run --measure app.texel` counts, for each of your functions (named `src/ui/screen.texel: draw`, from the folder that
holds `.git`, else the main file's): calls, time in itself and in total, time waiting (a task
suspended, the scheduler asleep), and what it allocated. It also gives wall and CPU time, peak memory, bytes read and
written, and bytes sent and received over `std/net`. Nothing of this is in a program built without the flag.

Mark a part of a function with `@measure "name"`, over one statement or a group. It makes no scope, and `return`, `break`
and `?` close it:

```
@measure "read" let text = fs.read_file(path)
@measure "parse"
  check(parse(text))
```

Each run is saved as `app.measure.json`, and the one before as `app.measure.prev.json`; `texelc measure OLD NEW` shows what
changed. Calls and allocations are exact. Times vary from run to run, often by 20% for short ones.

- Timing adds tens of nanoseconds per call, so tiny, much-called functions look slower than they are: use `prof` there.
- std's functions count as part of the function that calls them; a function written inline is `fn at line N`; generators
  are not measured.
- Compiled programs only (not `--interp` or `--jit`). WebAssembly gives the size of its memory as the peak, and no
  bytes read or written; its run is saved only under node. There are no GPU figures.

## What does not work (yet)

- Stepping through *macro-generated* code shows the line of the macro use.
- The interpreter debugger cannot step into C functions (they run to completion).
- `print` of an expression that makes a closure; a `watch` command; breakpoint conditions.
- Live replacement of code in a running program (the Smalltalk-style idea): needs the interpreter and compiled code to
  share one data layout. libffi support was the first step; see DESIGN.md.
