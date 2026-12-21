# Debugging texel programs

Three tools, from the same compiler:

|                            | what runs                              | use it for                                                                                                                                         |
|----------------------------|----------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------|
| `texel dbg FILE`           | the interpreter, under a prompt        | stepping, looking at texel values, trying expressions in the middle of a run; same on every platform                                               |
| REPL `:break`, `:debug on` | the interpreter, inside a REPL session | stopping in a function you are experimenting with, or looking around after an abort                                                                |
| `texel debug FILE`         | the compiled program, under **gdb**    | what the C compiler really made: optimiser-free build (`-O0 -g`), your `.texel` lines through `#line`, `str` and `array` printed as text and lists |

For memory problems on the compiled program: `texel run --sanitize FILE` (ASan/UBSan) and `valgrind` work on `texel build` output as usual.

## `texel dbg FILE`

```
$ texel dbg examples/fib.texel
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
- Commands come from standard input, so a session can be scripted: `printf 'break 8\nrun\nlocals\n' | texel dbg f.texel`
  (`tests/debug.sh` does that).
- `-l NAME` loads C libraries as for `texel run --interp`.

## In the REPL

`:break NAME` stops whenever that function is entered; `:breaks`, `:delete`; `:debug on` stops at an abort instead of
only reporting it. At a stop the same prompt appears (`bt`, `locals`, `print`, `step`, `continue`, `quit`); `quit`
returns to the REPL. In the REPL, `print` sees the declarations of the session *before* the input that is running.

## `texel debug FILE`

Builds with `-g -O0`, then starts gdb on it with a temporary breakpoint at the start of `main`. Break on texel lines
(`break file.texel:12`), print texel values (`info locals`, `print xs` shows `array[3] = {1, 2, 3}`, `print name`
shows `"texel"`). Variables named `tx_t1`... are compiler temporaries. Pass the source directory to gdb is automatic.
The printers live in `runtime/texel-gdb.py` (`source` it to use gdb directly on a build made with `texel build --keep-c`).

## What does not work (yet)

- Stepping through *macro-generated* code shows the line of the macro use.
- The interpreter debugger cannot step into C functions (they run to completion).
- `print` of an expression that makes a closure; a `watch` command; breakpoint conditions.
- Live replacement of code in a running program (the Smalltalk-style idea): needs the interpreter and compiled code to
  share one data layout. libffi support was the first step; see DESIGN.md.
