# LuaJIT, and what Texel's own interpreter and JIT should take from it (2026-12-29)

**Decided 2026-12-29: no new JIT or interpreter yet.** The C backend, the TinyCC `--jit` and the tree-walker are already three
things to keep up with a changing language. Come back when the language changes little, or when the speed of running without
compiling holds back real use. Meanwhile, prefer features that lower to the existing typed IR, so every backend gets them.

Read from LuaJIT `b82d612f` (MIT licence). A study: nothing is built. Today's `--jit` is TinyCC compiling the generated C in
memory; it does not watch the program run.

## What the speed comes from (measured)
Seconds, best of 3, x86-64, one machine with other programs running. `-joff` is the interpreter alone. The C column is `gcc -O2`.

|                                        | interpreter | JIT   | C     |
|----------------------------------------|-------------|-------|-------|
| `fib(32)`                              | 0.17        | 0.031 | 0.005 |
| 1,000 Lua tables, updated 20,000 times | 0.45        | 0.088 | 0.013 |
| the same with FFI structs              | **9.8**     | 0.025 | 0.017 |
| 10^8 calls of C's `abs`                | **13.3**    | 0.78  | 0.28  |
| 10^8 additions on `int64_t`            | **9.9**     | 0.16  | 0.061 |

- The JIT brings typed (FFI) loops close to C.
- **Without the JIT, FFI code is very slow**: the interpreter treats every C value as a boxed object and looks its type up each
  time. LuaJIT's fast interpreter is fast on *Lua* values.
- So copying its FFI would not give Texel a fast interpreter. Texel knows its types when compiling: its bytecode should say
  them (`add_i64`, `load_f64 base+8`), which LuaJIT's does not need to.

## How it is built
| Part         | Where                                                                          | What it does                                                                                                                                                                 |
|--------------|--------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Bytecode     | `lj_bc.h`                                                                      | 32-bit instructions (`op A B C` or `op A D`), register based, about 100 of them                                                                                              |
| Interpreter  | `vm_<arch>.dasc`                                                               | assembly; each instruction ends by loading the next and jumping through a table (`ins_NEXT`: 6 instructions), with that jump repeated in every handler for branch prediction |
| Hot counting | `hotloop` in the `.dasc`                                                       | loops and calls count down; at 56 a trace starts                                                                                                                             |
| Recorder     | `lj_record.c`, `lj_ffrecord.c`, `lj_crecord.c`                                 | follows one path as it runs and writes typed SSA (`lj_ir.h`), with guards                                                                                                    |
| Optimisers   | `lj_opt_fold.c`, `_mem`, `_narrow`, `_loop`, `_sink`, `_dce`                   | folding as code is recorded, load/store forwarding, loop hoisting, removing allocations that do not escape                                                                   |
| Snapshots    | `lj_snap.c`                                                                    | what the interpreter's state is at each guard, to go back to it                                                                                                              |
| Backend      | `lj_asm.c`, `lj_asm_<arch>.h`                                                  | SSA to machine code, backwards, assigning registers on the way                                                                                                               |
| C calls      | `lj_crecord.c` (in traces: `IR_CALLXS`), `lj_ccall.c` (interpreter, ABI rules) | a compiled call is a direct machine call                                                                                                                                     |
| Assembler    | `dynasm/`                                                                      | assembly with C-like macros, turned into C arrays when LuaJIT is built                                                                                                       |

Per processor, hand written:

|                | interpreter  | backend (`asm`, `emit`, `target`) |
|----------------|--------------|-----------------------------------|
| x86            | 6,100        | 4,100                             |
| x86-64         | 5,200        | (shared with x86)                 |
| ARM64          | 4,400        | 2,900                             |
| ARM, PPC, MIPS | 4,900-11,400 | 2,900-3,600                       |

There is no RISC-V or WebAssembly port.

## What to take, what to change
| Take                                                                        | Why                                                                                  |
|-----------------------------------------------------------------------------|--------------------------------------------------------------------------------------|
| 32-bit register bytecode                                                    | compact, cheap to decode, simple to generate from the typed IR (`selfhost/ir.texel`) |
| Assembly interpreter with DynASM                                            | the dispatch and register assignment are things a C compiler does badly              |
| Direct C calls                                                              | `lj_ccall.c` is a worked reference for passing structs under each ABI                |
| Folding, check removal, allocation sinking, linear-scan register assignment | known to pay, and small (the optimisers are about 5,000 lines)                       |

| Change                                     | Why                                                                                                                                                                               |
|--------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Typed instructions                         | no tags, boxing or type guards                                                                                                                                                    |
| **Compile whole functions, not traces**    | traces find out types and paths that Texel already states. Without speculation there are no snapshots and no going back to the interpreter, which removes a large and subtle part |
| Reference counts, not a tracing collector  | Texel's `drop` happens at a known moment. `Retain`/`Release` are explicit in the IR; the JIT has to remove pairs, or they will dominate                                           |
| Overflow and bounds checks as instructions | part of the language; the compiler removes those it can prove, as the C backend does                                                                                              |

Tracing could still help later with interface calls and closures. Decide that from measurements.

## Proposed design and order
1. **Bytecode** from the typed IR, with a textual dump. Everything after reads it.
2. **A portable interpreter in C** (computed goto). It runs everywhere, WebAssembly included, and stays as the fallback.
3. **Assembly interpreter** for x86-64, then ARM64, with DynASM. Measure against step 2 first: this is worth it only for the gap.
4. **Baseline compiler** for x86-64: one function at a time, a fixed pattern for each instruction, direct C calls.
5. **Optimising compiler** for hot functions.

Steps 1 and 2 are useful alone and replace the tree-walking interpreter. Each processor after the first costs thousands of
lines again for 3 to 5; knowing one port makes the next easier to plan and debug, not free.

Copy-and-patch (C snippets compiled ahead, patched together at run time) is the alternative for step 4: more processors for
less work, probably slower code. Choose when step 2 exists.

## Open
- How the REPL and reloading replace a compiled function (a table of function addresses is the simple way).
- ARM64 macOS forbids memory that is writable and executable at once.
- Threads: one bytecode, separate hot counts.
- Not measured: LuaJIT on ARM64, its memory use, and how long it takes to compile.
