# Stack switching: ours, minicoro, libaco

Needs clones at `~/Code/minicoro` and `~/Code/libaco`. Run from this folder.

```
L=~/Code/libaco; M=~/Code/minicoro
gcc -O2 -I ../../runtime ours.c -o /tmp/ours
gcc -O2 -I $M -DNAME='"minicoro"' mco.c -o /tmp/mco           # also -DMCO_USE_VMEM_ALLOCATOR, -DMCO_USE_UCONTEXT
gcc -O2 -I $L aco.c $L/aco.c $L/acosw.S -o /tmp/aco           # also -DACO_CONFIG_SHARE_FPU_MXCSR_ENV
/tmp/ours 1024                                                # bytes of stack each parked task has used; `aco 1024 shared`
zig cc -target aarch64-linux-musl -O2 -I $M port.c -o /tmp/port && qemu-aarch64 /tmp/port
```

gcc 16, 4-core x86-64 Linux, 2026-12-27:

| | switch | create + run + free | per parked task, 1 KB / 16 KB of stack used |
|---|---|---|---|
| ours, before reusing stacks | 11 ns | 12-14 µs | 4 / 20 KB |
| ours, reusing stacks (now in `rt.h`) | 11 ns | 30 ns | 4 KB / not run |
| libaco | 26-34 ns; 11-13 ns without saving FPU control words | 50-120 ns | 4.4 / 20 KB |
| libaco, shared stack | 33 ns, plus copying: 60 ns at 1 KB, 840 ns at 16 KB | 90 ns | 2.2 / 21 KB |
| minicoro | 15-17 ns | 2 µs | 46 / 51 KB |
| minicoro, virtual memory | 16-20 ns | 15 µs | 12 / 28 KB |
| minicoro, ucontext | 480 ns | 3.3 µs | 46 KB |

`port.c` (20 coroutines, 50 frames deep, floating point across switches) ran correctly with minicoro on i386, aarch64, 32-bit ARM
and riscv64 Linux (QEMU) and 32- and 64-bit Windows (Wine). It built, but was not run, for aarch64 Windows, both macOS, FreeBSD
and WASI. Under TinyCC it works only through `ucontext`: its assembly does not compile there.
