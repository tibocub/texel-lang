/* texel runtime, version 0. Plain ISO C11. GNU/Clang built-ins are used only when
 * present (define TX_PORTABLE to force the portable code). The semantics here are the
 * ones written down in compiler/ir.nim; a texel program that would hit C's undefined
 * behavior stops with "texel: <what> at <file>:<line>" and exit status 101 instead. */
#ifndef TEXEL_RT_H
#define TEXEL_RT_H

/* Sockets (std/net), built with -DTX_NET. winsock2.h has to come before anything that pulls in windows.h. */
#if defined(TX_NET) && defined(_WIN32)
#  include <winsock2.h>
#  include <ws2tcpip.h>
#endif
#if defined(TX_NET) && !defined(_WIN32) && !defined(__FreeBSD__) && !defined(_DEFAULT_SOURCE)
#  define _DEFAULT_SOURCE 1          /* getaddrinfo and friends next to -std=c11 */
#endif

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#if defined(__MINGW32__) && !defined(__USE_MINGW_ANSI_STDIO)
#  define __USE_MINGW_ANSI_STDIO 1          /* C99's printf formats (%zu), not msvcrt's */
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#ifdef __EMSCRIPTEN__
/* Node stays alive for work still pending (tasks), and `exit` then loses the status: a failed program would seem to have succeeded. So
 * the status is told to Node too. */
void emscripten_run_script(const char *script);
static inline _Noreturn void tx_wasm_exit(int status) {
  char js[128];
  snprintf(js, sizeof js, "if(typeof process==='object')process.on('exit',function(){process.exitCode=%d})", status);
  emscripten_run_script(js);
  exit(status);
}
#define exit(status) tx_wasm_exit(status)
#endif
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic ignored "-Wmissing-braces"      /* `{0}` for a zeroed struct that starts with a struct or an array is correct C */
#endif

/* Threads. A program that starts threads is built with -DTX_THREADS (the compiler adds it for `spawn_thread`). The runtime's own state
 * (the string-building stack, the deferred-free queue, the "panicking" flag) is then per thread, and the leak counter is atomic.
 * Without it nothing is thread-local, so ordinary programs pay nothing: thread-local storage on mingw drags a DLL into every program,
 * and TinyCC (--jit) cannot run it at all. Reference counts stay non-atomic: no counted object is ever shared between threads. */
#ifdef TX_THREADS
#  ifdef __TINYC__
#    error "texel: threads need a C compiler with thread-local storage; TinyCC (--jit) has none"
#  endif
#  include <stdatomic.h>
#  define TX_TLS _Thread_local
typedef _Atomic long tx_counter;
#else
#  define TX_TLS
typedef long tx_counter;
#endif

/* The runtime comes in three forms, chosen by what a translation unit defines before it includes this file:
 *   (nothing)          one file: the generated C and the whole runtime in it, everything `static`. This is what `texelc build` writes by default.
 *   TX_RT_SPLIT        a unit of a program built in pieces: the types, macros, inline functions and declarations of the runtime, and no more. The state
 *                      and the functions that are not `static inline` are in another unit, so there is one collector, one leak counter and one stack of
 *                      string buffers for the whole program however many units it has.
 *   TX_RT_IMPL         that other unit: `#define TX_RT_IMPL` and include this file, nothing else, and it holds the definitions.
 * The same -D flags (TX_THREADS, TX_NET, TX_TASKS, TX_LEAKCHECK, ...) must reach every unit and the runtime unit alike: they change what is in here.
 * How an item is written: a function that is not `static inline` is declared with TX_RT_API and defined, under `#if TX_RT_BODIES`, with TX_RT_DEF; a
 * variable is written TX_RT_VAR(declaration) or TX_RT_VARI(declaration, initial value). `static inline` functions are in every unit that includes this. */
#ifdef TX_RT_IMPL
#  ifndef TX_RT_SPLIT
#    define TX_RT_SPLIT 1
#  endif
#  define TX_RT_DEF
#else
#  define TX_RT_DEF static
#endif
#ifdef TX_RT_SPLIT
#  define TX_RT_API extern
#else
#  define TX_RT_API static
#endif
#if defined(TX_RT_SPLIT) && !defined(TX_RT_IMPL)
#  define TX_RT_BODIES 0
#  define TX_RT_VAR(decl) extern decl
#  define TX_RT_VARI(decl, ...) extern decl
#elif defined(TX_RT_IMPL)
#  define TX_RT_BODIES 1
#  define TX_RT_VAR(decl) extern decl; decl
#  define TX_RT_VARI(decl, ...) extern decl; decl = __VA_ARGS__
#else
#  define TX_RT_BODIES 1
#  define TX_RT_VAR(decl) static decl
#  define TX_RT_VARI(decl, ...) static decl = __VA_ARGS__
#endif

/* Branch hints: a check that fails is rare, and what it calls never returns, so keep it out of the way of the code that runs. */
#if defined(__GNUC__) || defined(__clang__)
#  define TX_UNLIKELY(x) __builtin_expect(!!(x), 0)
#  define TX_COLD __attribute__((cold, noinline, unused))
#  define TX_NOINLINE __attribute__((noinline))
#else
#  define TX_UNLIKELY(x) (x)
#  define TX_COLD
#  define TX_NOINLINE
#endif

/* A string: bytes + length, and the counted buffer that owns them (NULL for a literal). */
struct tx_obj;
typedef struct { const char *p; size_t n; struct tx_obj *own; } tx_str;
#define TX_STR(lit) ((tx_str){ (lit), sizeof(lit) - 1, NULL })
static inline void tx_no_copy(void) { fputs("texel: internal error: an own value was copied\n", stderr); abort(); }
TX_RT_VAR(int tx_argc);
TX_RT_VAR(char **tx_argv);

TX_RT_VARI(TX_TLS int tx_panicking, 0);
TX_RT_API TX_COLD _Noreturn void tx_panic(const char *what, const char *loc);
#if TX_RT_BODIES
TX_RT_DEF TX_COLD _Noreturn void tx_panic(const char *what, const char *loc) {
  tx_panicking = 1;
  fflush(stdout);
  fprintf(stderr, "texel: %s at %s\n", what, loc);
  exit(101);
}
#endif
TX_RT_API TX_COLD _Noreturn void tx_panic_str(tx_str what, const char *loc);
#if TX_RT_BODIES
TX_RT_DEF TX_COLD _Noreturn void tx_panic_str(tx_str what, const char *loc) {
  tx_panicking = 1;
  fflush(stdout);
  fprintf(stderr, "texel: %.*s at %s\n", (int)what.n, what.p, loc);
  exit(101);
}
#endif

/* A crash that C leaves to the system (recursion past the end of the stack, a NULL pointer in `unsafe` code) says what happened before the
 * process ends. It runs on its own stack, since the program's is the one that is full. Only a message: nothing relies on the fault happening.
 * Any other fault is passed on, so debuggers and core dumps see it as before. Off under the sanitizers, which report more.
 * shortcut: the main thread on POSIX only; give each started thread its own signal stack, and Windows a vectored handler, when needed. */
#if defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define TX_HAS_ASAN 1
#  endif
#endif
#if !defined(_WIN32) && !defined(__TINYC__) && !defined(__EMSCRIPTEN__) && !defined(__SANITIZE_ADDRESS__) && !defined(TX_HAS_ASAN)
#  include <signal.h>
#endif
#if defined(SA_ONSTACK) && defined(SA_SIGINFO)
#  include <sys/resource.h>
#  include <unistd.h>
TX_RT_VAR(uintptr_t tx_stack_top);
TX_RT_VAR(uintptr_t tx_stack_size);
#ifdef TX_TASKS
#define TX_FIB_GUARD (64 * 1024)           /* never usable, below each stack: a frame larger than a page must not jump over it */
TX_RT_VAR(TX_TLS uintptr_t tx_fib_guard); /* the guard below the running task's stack */
#endif
TX_RT_API void tx_on_fault(int sig, siginfo_t *si, void *ctx);
#if TX_RT_BODIES
TX_RT_DEF void tx_on_fault(int sig, siginfo_t *si, void *ctx) {
  uintptr_t at = (uintptr_t)si->si_addr;
  const char *msg = NULL;
  (void)ctx;
  if (at < 65536) msg = "texel: read or write through a NULL pointer\n";
  else if (at < tx_stack_top && tx_stack_top - at < tx_stack_size + 65536) msg = "texel: stack overflow (recursion too deep)\n";
#ifdef TX_TASKS
  if (tx_fib_guard && at >= tx_fib_guard && at < tx_fib_guard + TX_FIB_GUARD) msg = "texel: stack overflow in a task (recursion too deep)\n";
#endif
  if (msg && si->si_code > 0) { if (write(2, msg, strlen(msg)) < 0) {} _exit(101); }
  signal(sig, SIG_DFL);                 /* returning faults again, now with the default action */
}
#endif
static inline void tx_crash_guard(void) {
  static char stack[65536];
  char here;
  stack_t ss; struct sigaction sa; struct rlimit rl;
  tx_stack_top = (uintptr_t)&here;
  tx_stack_size = getrlimit(RLIMIT_STACK, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY ? (uintptr_t)rl.rlim_cur : (uintptr_t)1 << 30;
  memset(&ss, 0, sizeof ss); ss.ss_sp = stack; ss.ss_size = sizeof stack;
  if (sigaltstack(&ss, NULL) != 0) return;
  memset(&sa, 0, sizeof sa); sa.sa_sigaction = tx_on_fault; sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGSEGV, &sa, NULL); sigaction(SIGBUS, &sa, NULL);
}
#else
static inline void tx_crash_guard(void) {}
#endif

/* ---- Tasks (std/task): fibers on one thread. The thread's own stack is the hub: a task runs when the hub resumes it and goes back to the
 * hub when it waits. Built with -DTX_TASKS. Handles are integers, for texel. */
#ifdef TX_TASKS
#define TX_FIB_STACK (256 * 1024)          /* reserved; only the pages used are real memory */
#ifndef TX_FIB_GUARD
#  define TX_FIB_GUARD (64 * 1024)
#endif
#if defined(__EMSCRIPTEN__)
#  include <emscripten.h>
static inline void tx_fib_idle(int32_t ms) { emscripten_sleep((unsigned)ms); }      /* also gives a browser its event loop back */
#elif defined(_WIN32)
#  include <windows.h>
static inline void tx_fib_idle(int32_t ms) { Sleep((DWORD)ms); }
#else
#  include <poll.h>
static inline void tx_fib_idle(int32_t ms) { poll(NULL, 0, ms); }
#endif
/* A finished task's stack is kept for the next one (mapping one costs several microseconds, reusing it tens of nanoseconds): the
 * function on it loops, so it needs no setting up again. Each system below gives tx_fib_make, tx_fib_destroy, tx_fib_resume and
 * tx_fib_suspend. */
#define TX_FIB_KEPT 128
typedef struct tx_fib {
  struct tx_fib *next;                     /* in the list of finished ones */
  void (*entry)(void);                     /* must end with tx_fib_suspend(1) */
  size_t len;
  int dead;
  void *os;                                /* the saved stack pointer, or the Windows fiber */
  char *mem, *aux;
  void *asan, *tsan;
  unsigned valgrind;
  void *measured;                          /* -DTX_MEASURE: this task's open functions */
} tx_fib;
TX_RT_VAR(TX_TLS tx_fib *tx_fib_cur);     /* the task running, NULL on the thread's own stack */
/* One scheduler per thread, run from its own stack. Only a build without threads can ask for a second inside a task: a worker thread
 * that spawns, started by a task. */
static inline void tx_fib_enter(uint64_t h) {
  if (TX_UNLIKELY(tx_fib_cur != NULL))
    tx_panic("without threads, a task cannot start a thread whose worker spawns tasks", "std/thread");
  tx_fib_cur = (tx_fib *)(uintptr_t)h;
}
static inline void tx_fib_forget(tx_fib *f) {           /* -DTX_MEASURE keeps a task's open frames beside its stack */
  if (f->measured) { free(*(void **)f->measured); free(f->measured); f->measured = NULL; }
}
TX_RT_VAR(TX_TLS tx_fib *tx_fib_kept);
TX_RT_VAR(TX_TLS int tx_fib_nkept);
TX_RT_API void tx_fib_run(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_fib_run(void) {
  tx_fib *f = tx_fib_cur;
  for (;;) {
    f->entry();
    if (!f->dead) abort();
    f->dead = 0;                           /* resumed again: it has a new entry */
  }
}
#endif

#if defined(_WIN32)
#  include <windows.h>
TX_RT_VAR(TX_TLS void *tx_hub);
TX_RT_API void CALLBACK tx_fib_start(void *p);
#if TX_RT_BODIES
TX_RT_DEF void CALLBACK tx_fib_start(void *p) { (void)p; tx_fib_run(); }
#endif
static inline void tx_fib_make(tx_fib *f) {
  if (!tx_hub) tx_hub = ConvertThreadToFiber(NULL);
  f->os = CreateFiberEx(4096, f->len, 0, tx_fib_start, NULL);
  if (!tx_hub || !f->os) tx_panic("out of memory for a task's stack", "spawn");
}
static inline void tx_fib_destroy(tx_fib *f) { DeleteFiber(f->os); }
static inline void tx_fib_resume(uint64_t h) { tx_fib_enter(h); SwitchToFiber(tx_fib_cur->os); tx_fib_cur = NULL; }
static inline void tx_fib_suspend(int32_t dead) { tx_fib_cur->dead = dead; SwitchToFiber(tx_hub); }

#elif defined(__EMSCRIPTEN__)
#  include <emscripten/fiber.h>
#define TX_FIB_C (64 * 1024)
#define TX_FIB_A (32 * 1024)
TX_RT_VAR(TX_TLS emscripten_fiber_t tx_hub);
TX_RT_VAR(TX_TLS char tx_hub_a[TX_FIB_A]);
TX_RT_VAR(TX_TLS int tx_hub_ready);
TX_RT_API void tx_fib_start(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_fib_start(void *p) { (void)p; tx_fib_run(); }
#endif
static inline void tx_fib_make(tx_fib *f) {
  if (!tx_hub_ready) { emscripten_fiber_init_from_current_context(&tx_hub, tx_hub_a, sizeof tx_hub_a); tx_hub_ready = 1; }
  if (!(f->os = malloc(sizeof(emscripten_fiber_t))) || !(f->mem = (char *)aligned_alloc(16, TX_FIB_C)) || !(f->aux = (char *)malloc(TX_FIB_A)))
    tx_panic("out of memory for a task's stack", "spawn");
  emscripten_fiber_init((emscripten_fiber_t *)f->os, tx_fib_start, NULL, f->mem, TX_FIB_C, f->aux, TX_FIB_A);
}
static inline void tx_fib_destroy(tx_fib *f) { free(f->mem); free(f->aux); free(f->os); }
static inline void tx_fib_resume(uint64_t h) { tx_fib_enter(h); emscripten_fiber_swap(&tx_hub, (emscripten_fiber_t *)tx_fib_cur->os); tx_fib_cur = NULL; }
static inline void tx_fib_suspend(int32_t dead) { tx_fib_cur->dead = dead; emscripten_fiber_swap((emscripten_fiber_t *)tx_fib_cur->os, &tx_hub); }

#else
#  include <sys/mman.h>
#  ifndef MAP_ANONYMOUS
#    define MAP_ANONYMOUS MAP_ANON
#  endif
#  ifndef MAP_NORESERVE
#    define MAP_NORESERVE 0
#  endif
#  if defined(TX_HAS_ASAN) || defined(__SANITIZE_ADDRESS__)
#    define TX_FIB_ASAN 1
#    include <sanitizer/common_interface_defs.h>
#  endif
#  if defined(__SANITIZE_THREAD__)
#    define TX_FIB_TSAN 1
#  elif defined(__has_feature)
#    if __has_feature(thread_sanitizer)
#      define TX_FIB_TSAN 1
#    endif
#  endif
#  ifdef TX_FIB_TSAN
#    include <sanitizer/tsan_interface.h>
TX_RT_VAR(TX_TLS void *tx_hub_tsan);
#  endif
#  ifdef __has_include
#    if __has_include(<valgrind/valgrind.h>)
#      include <valgrind/valgrind.h>
#      define TX_FIB_VALGRIND 1
#    endif
#  endif

/* The switch: save the registers a called function must keep, and the stack pointer in *from; take up the stack at `to`. A new
 * stack is laid out as if tx_fib_run had been switched away from: TX_FIB_WORDS words, the one at TX_FIB_PC being where to go.
 * Register lists as in each system's calling convention, checked against minicoro (MIT-0) and LuaCoco (MIT, Mike Pall). */
#  define TX_STR2(x) #x
#  define TX_XSTR(x) TX_STR2(x)
#  ifndef __USER_LABEL_PREFIX__
#    define __USER_LABEL_PREFIX__           /* TinyCC: ELF, no prefix */
#  endif
#  define TX_SYM TX_XSTR(__USER_LABEL_PREFIX__) "tx_fib_swi"
#  if !defined(TX_FIB_UCONTEXT) && defined(__x86_64__)
#    define TX_FIB_WORDS 8
#    define TX_FIB_PC 6
#if TX_RT_BODIES
__asm__(".text\n.globl " TX_SYM "\n" TX_SYM ":\n"
        " pushq %rbp\n pushq %rbx\n pushq %r12\n pushq %r13\n pushq %r14\n pushq %r15\n"
        " movq %rsp,(%rdi)\n movq %rsi,%rsp\n"
        " popq %r15\n popq %r14\n popq %r13\n popq %r12\n popq %rbx\n popq %rbp\n ret\n");
#endif
#  elif !defined(TX_FIB_UCONTEXT) && defined(__i386__)
#    define TX_FIB_WORDS 6
#    define TX_FIB_PC 4
#if TX_RT_BODIES
__asm__(".text\n.globl " TX_SYM "\n" TX_SYM ":\n"
        " movl 4(%esp),%eax\n movl 8(%esp),%edx\n pushl %ebp\n pushl %ebx\n pushl %esi\n pushl %edi\n"
        " movl %esp,(%eax)\n movl %edx,%esp\n popl %edi\n popl %esi\n popl %ebx\n popl %ebp\n ret\n");
#endif
#  elif !defined(TX_FIB_UCONTEXT) && defined(__aarch64__)
#    define TX_FIB_WORDS 20
#    define TX_FIB_PC 11                    /* x30 */
#if TX_RT_BODIES
__asm__(".text\n.p2align 2\n.globl " TX_SYM "\n" TX_SYM ":\n"
        " sub sp,sp,#160\n"
        " stp x19,x20,[sp]\n stp x21,x22,[sp,#16]\n stp x23,x24,[sp,#32]\n stp x25,x26,[sp,#48]\n stp x27,x28,[sp,#64]\n stp x29,x30,[sp,#80]\n"
        " stp d8,d9,[sp,#96]\n stp d10,d11,[sp,#112]\n stp d12,d13,[sp,#128]\n stp d14,d15,[sp,#144]\n"
        " mov x9,sp\n str x9,[x0]\n mov sp,x1\n"
        " ldp x19,x20,[sp]\n ldp x21,x22,[sp,#16]\n ldp x23,x24,[sp,#32]\n ldp x25,x26,[sp,#48]\n ldp x27,x28,[sp,#64]\n ldp x29,x30,[sp,#80]\n"
        " ldp d8,d9,[sp,#96]\n ldp d10,d11,[sp,#112]\n ldp d12,d13,[sp,#128]\n ldp d14,d15,[sp,#144]\n"
        " add sp,sp,#160\n ret\n");
#endif
#  elif !defined(TX_FIB_UCONTEXT) && defined(__arm__) && (!defined(__ARM_ARCH_PROFILE) || __ARM_ARCH_PROFILE != 'M')
#    ifdef __ARM_FP
#      define TX_FIB_WORDS 26               /* d8-d15, r3-r11, lr */
#      define TX_FIB_PC 25
#      define TX_FIB_VPUSH " vpush {d8-d15}\n"
#      define TX_FIB_VPOP " vpop {d8-d15}\n"
#    else
#      define TX_FIB_WORDS 10
#      define TX_FIB_PC 9
#      define TX_FIB_VPUSH ""
#      define TX_FIB_VPOP ""
#    endif
#if TX_RT_BODIES
__asm__(".text\n.arm\n.p2align 2\n.globl " TX_SYM "\n.type " TX_SYM ",%function\n" TX_SYM ":\n"
        " push {r3-r11,lr}\n" TX_FIB_VPUSH " mov r2,sp\n str r2,[r0]\n mov sp,r1\n" TX_FIB_VPOP " pop {r3-r11,lr}\n bx lr\n");
#endif
#  elif !defined(TX_FIB_UCONTEXT) && defined(__riscv) && __riscv_xlen == 64
#    define TX_FIB_WORDS 26
#    define TX_FIB_PC 0                     /* ra */
#    define TX_RV_S(op, r) " " op " ra,0(sp)\n " op " s0,8(sp)\n " op " s1,16(sp)\n " op " s2,24(sp)\n " op " s3,32(sp)\n " op " s4,40(sp)\n " op " s5,48(sp)\n " \
                          op " s6,56(sp)\n " op " s7,64(sp)\n " op " s8,72(sp)\n " op " s9,80(sp)\n " op " s10,88(sp)\n " op " s11,96(sp)\n"
#    if defined(__riscv_flen) && __riscv_flen == 64
#      define TX_RV_F(op) " " op " fs0,104(sp)\n " op " fs1,112(sp)\n " op " fs2,120(sp)\n " op " fs3,128(sp)\n " op " fs4,136(sp)\n " op " fs5,144(sp)\n " \
                          op " fs6,152(sp)\n " op " fs7,160(sp)\n " op " fs8,168(sp)\n " op " fs9,176(sp)\n " op " fs10,184(sp)\n " op " fs11,192(sp)\n"
#    else
#      define TX_RV_F(op) ""
#    endif
#if TX_RT_BODIES
__asm__(".text\n.p2align 2\n.globl " TX_SYM "\n" TX_SYM ":\n"
        " addi sp,sp,-208\n" TX_RV_S("sd", 0) TX_RV_F("fsd") " sd sp,0(a0)\n mv sp,a1\n" TX_RV_S("ld", 0) TX_RV_F("fld") " addi sp,sp,208\n ret\n");
#endif
#  else
#    ifndef TX_FIB_UCONTEXT
#      define TX_FIB_UCONTEXT 1            /* any other Unix: slower (it saves the signal mask at each switch), but it runs */
#    endif
#    include <ucontext.h>
#  endif

#  ifndef TX_FIB_UCONTEXT
void tx_fib_swi(void **from, void *to);
TX_RT_VAR(TX_TLS void *tx_hub_sp);
#  else
TX_RT_VAR(TX_TLS ucontext_t tx_hub_uc);
#  endif
#  ifdef TX_FIB_ASAN
TX_RT_VAR(TX_TLS const void *tx_hub_low);
TX_RT_VAR(TX_TLS size_t tx_hub_len);
TX_RT_VAR(TX_TLS void *tx_hub_fake);
#  endif
TX_RT_API void tx_fib_start(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_fib_start(void) {
#  ifdef TX_FIB_ASAN
  __sanitizer_finish_switch_fiber(NULL, &tx_hub_low, &tx_hub_len);
#  endif
  tx_fib_run();
}
#endif
static inline void tx_fib_make(tx_fib *f) {
  f->mem = (char *)mmap(NULL, f->len + TX_FIB_GUARD, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  if (f->mem == (char *)MAP_FAILED || mprotect(f->mem, TX_FIB_GUARD, PROT_NONE) != 0) tx_panic("out of memory for a task's stack", "spawn");
#  ifndef TX_FIB_UCONTEXT
  {
    uintptr_t *sp = (uintptr_t *)(void *)(f->mem + TX_FIB_GUARD + f->len) - TX_FIB_WORDS;
    memset(sp, 0, TX_FIB_WORDS * sizeof *sp);
    sp[TX_FIB_PC] = (uintptr_t)tx_fib_start;
    f->os = sp;
  }
#  else
  {
    ucontext_t *u = (ucontext_t *)malloc(sizeof *u);
    if (!u || getcontext(u) != 0) tx_panic("out of memory", "spawn");
    u->uc_stack.ss_sp = f->mem + TX_FIB_GUARD; u->uc_stack.ss_size = f->len; u->uc_link = NULL;
    makecontext(u, tx_fib_start, 0);
    f->os = u;
  }
#  endif
#  ifdef TX_FIB_VALGRIND
  f->valgrind = VALGRIND_STACK_REGISTER(f->mem + TX_FIB_GUARD, f->mem + TX_FIB_GUARD + f->len);
#  endif
#  ifdef TX_FIB_TSAN
  f->tsan = __tsan_create_fiber(0);
#  endif
}
static inline void tx_fib_destroy(tx_fib *f) {
#  ifdef TX_FIB_TSAN
  __tsan_destroy_fiber(f->tsan);
#  endif
#  ifdef TX_FIB_VALGRIND
  VALGRIND_STACK_DEREGISTER(f->valgrind);
#  endif
#  ifdef TX_FIB_UCONTEXT
  free(f->os);
#  endif
  munmap(f->mem, f->len + TX_FIB_GUARD);
}
static inline void tx_fib_resume(uint64_t h) {
  tx_fib_enter(h);
#  ifdef SA_ONSTACK
  tx_fib_guard = (uintptr_t)tx_fib_cur->mem;
#  endif
#  ifdef TX_FIB_ASAN
  __sanitizer_start_switch_fiber(&tx_hub_fake, tx_fib_cur->mem + TX_FIB_GUARD, tx_fib_cur->len);
#  endif
#  ifdef TX_FIB_TSAN
  tx_hub_tsan = __tsan_get_current_fiber();
  __tsan_switch_to_fiber(tx_fib_cur->tsan, 0);
#  endif
#  ifndef TX_FIB_UCONTEXT
  tx_fib_swi(&tx_hub_sp, tx_fib_cur->os);
#  else
  swapcontext(&tx_hub_uc, (ucontext_t *)tx_fib_cur->os);
#  endif
#  ifdef TX_FIB_ASAN
  __sanitizer_finish_switch_fiber(tx_hub_fake, NULL, NULL);
#  endif
#  ifdef SA_ONSTACK
  tx_fib_guard = 0;
#  endif
  tx_fib_cur = NULL;
}
static inline void tx_fib_suspend(int32_t dead) {
  tx_fib *f = tx_fib_cur;
  f->dead = dead;
#  ifdef TX_FIB_ASAN
  __sanitizer_start_switch_fiber(&f->asan, tx_hub_low, tx_hub_len);
#  endif
#  ifdef TX_FIB_TSAN
  __tsan_switch_to_fiber(tx_hub_tsan, 0);
#  endif
#  ifndef TX_FIB_UCONTEXT
  tx_fib_swi(&f->os, tx_hub_sp);
#  else
  swapcontext((ucontext_t *)f->os, &tx_hub_uc);
#  endif
#  ifdef TX_FIB_ASAN
  __sanitizer_finish_switch_fiber(f->asan, &tx_hub_low, &tx_hub_len);
#  endif
}
#endif

/* x86 shadow stacks (CET) need their own switching, which is not written: say so instead of crashing. texelc builds with
 * -fcf-protection=none, so this only meets a program someone compiled by hand, on a system with shadow stacks turned on. */
static inline void tx_fib_check_shadow_stack(void) {
#if defined(__CET__) && defined(__x86_64__) && !defined(_WIN32)
#  if __CET__ & 2
  uint64_t ssp = 0;
  __asm__ volatile("rdsspq %0" : "+r"(ssp));
  if (ssp) tx_panic("tasks cannot run with a shadow stack: compile with -fcf-protection=none", "spawn");
#  endif
#endif
}

/* `kib` is the stack's size in KiB, 0 for the usual one. */
static inline uint64_t tx_fib_new(void (*entry)(void), int32_t kib) {
  size_t len = kib ? (size_t)kib * 1024 : TX_FIB_STACK;
  tx_fib *f = tx_fib_kept;
  if (f && f->len == len) { tx_fib_kept = f->next; tx_fib_nkept--; }
  else {
    tx_fib_check_shadow_stack();
    f = (tx_fib *)calloc(1, sizeof *f);
    if (!f) tx_panic("out of memory", "spawn");
    f->len = len;
    tx_fib_make(f);
  }
  f->entry = entry;
  return (uint64_t)(uintptr_t)f;
}
/* Only a finished one (or one never resumed). */
static inline void tx_fib_free(uint64_t h) {
  tx_fib *f = (tx_fib *)(uintptr_t)h;
  if (tx_fib_nkept < TX_FIB_KEPT) { f->next = tx_fib_kept; tx_fib_kept = f; tx_fib_nkept++; return; }
  tx_fib_destroy(f); tx_fib_forget(f); free(f);
}
/* A thread that ends gives back what it kept. */
static inline void tx_fib_drain(void) {
  while (tx_fib_kept) { tx_fib *f = tx_fib_kept; tx_fib_kept = f->next; tx_fib_destroy(f); tx_fib_forget(f); free(f); }
  tx_fib_nkept = 0;
}

/* For the interpreter: libclang, loaded to read C headers, replaces the crash handler with one that cannot run on a full stack. */
static inline void tx_fib_crash_guard(void) { tx_crash_guard(); }
#endif

/* ---- -DTX_MEASURE (texelc run --measure): time and memory per function and per `@measure` mark. Nothing of this exists without it.
 * Each open function or mark is a frame on its task's own stack, so tasks that take turns do not mix; time a task spends suspended,
 * and time the scheduler spends running others, is `waited`, not time of the functions above. The per-place totals are plain
 * integers: with threads they are approximate. ---- */
#ifdef TX_MEASURE
#include <time.h>
#ifdef _WIN32
#  include <windows.h>
#  define PSAPI_VERSION 2                  /* GetProcessMemoryInfo from kernel32: nothing more to link */
#  include <psapi.h>
#endif
#ifdef __EMSCRIPTEN__
#  include <emscripten.h>
#  include <emscripten/heap.h>
#endif
#if !defined(_WIN32) && !defined(__EMSCRIPTEN__)
#  include <sys/resource.h>
#endif
#define TX_M_PLACES 8192
typedef struct { const char *name; int len; uint64_t calls, total, self, waited, allocs, bytes; } tx_mplace;
typedef struct { int32_t id; uint64_t start, child, waited, allocs, bytes; } tx_mframe;
typedef struct { tx_mframe *f; int n, cap; uint64_t left_at; } tx_mstack;
TX_RT_VAR(tx_mplace tx_mplaces[TX_M_PLACES]);
TX_RT_VAR(TX_TLS tx_mstack tx_mmain);
TX_RT_VAR(TX_TLS tx_mstack *tx_mcur);
TX_RT_VAR(uint64_t tx_m_started);
TX_RT_VAR(uint64_t tx_m_sent);
TX_RT_VAR(uint64_t tx_m_received); /* bytes over std/net's sockets */
static inline uint64_t tx_m_now(void) {
#if defined(_WIN32)
  static LARGE_INTEGER hz; LARGE_INTEGER t;
  if (!hz.QuadPart) QueryPerformanceFrequency(&hz);
  QueryPerformanceCounter(&t);
  return (uint64_t)((double)t.QuadPart * 1e9 / (double)hz.QuadPart);
#else
  struct timespec t;
#  if defined(CLOCK_MONOTONIC)
  clock_gettime(CLOCK_MONOTONIC, &t);
#  else
  timespec_get(&t, TIME_UTC);
#  endif
  return (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec;
#endif
}
static inline tx_mstack *tx_m_stack(void) { return tx_mcur ? tx_mcur : &tx_mmain; }
static inline void tx_m_alloc(size_t bytes) {
  tx_mstack *s = tx_m_stack();
  if (s->n) { s->f[s->n - 1].allocs++; s->f[s->n - 1].bytes += bytes; }
}
/* closes the frames from the top down to `depth`: more than one when a mark was left by `break` or the program ended inside it */
TX_RT_API void tx_m_close(tx_mstack *s, int depth, uint64_t now);
#if TX_RT_BODIES
TX_RT_DEF void tx_m_close(tx_mstack *s, int depth, uint64_t now) {
  while (s->n > depth) {
    tx_mframe *f = &s->f[--s->n];
    tx_mplace *p = &tx_mplaces[f->id];
    uint64_t total = now - f->start > f->waited ? now - f->start - f->waited : 0;
    int inner = 0;                         /* a recursive call's time is already in the outer call's total */
    for (int i = 0; i < s->n && i < 256 && !inner; i++) inner = s->f[i].id == f->id;
    p->calls++;
    p->self += total > f->child ? total - f->child : 0;
    if (!inner) { p->total += total; p->waited += f->waited; }
    p->allocs += f->allocs; p->bytes += f->bytes;
    if (s->n) { s->f[s->n - 1].child += total; s->f[s->n - 1].waited += f->waited; }
  }
}
#endif
static inline int32_t tx_m_enter(int32_t id, tx_str name) {
  tx_mstack *s = tx_m_stack();
  if (id >= TX_M_PLACES) id = TX_M_PLACES - 1;
  if (!tx_mplaces[id].name) { tx_mplaces[id].name = name.p; tx_mplaces[id].len = (int)name.n; }
  if (s->n == s->cap) {
    int cap = s->cap ? s->cap * 2 : 64;
    tx_mframe *f = (tx_mframe *)realloc(s->f, (size_t)cap * sizeof *f);
    if (!f) abort();
    s->f = f; s->cap = cap;
  }
  memset(&s->f[s->n], 0, sizeof s->f[0]);
  s->f[s->n].id = id;
  s->f[s->n].start = tx_m_now();
  return s->n++;
}
static inline int32_t tx_m_leave(int32_t depth) { tx_m_close(tx_m_stack(), depth, tx_m_now()); return 0; }

TX_RT_API void tx_m_report(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_m_report(void) {
  static int done;
  if (done++) return;
  uint64_t now = tx_m_now(), wall = now - tx_m_started;
  long long peak = -1, rd = -1, wr = -1;                /* -1: this system does not tell */
  double cpu = (double)clock() / CLOCKS_PER_SEC;
  static tx_mplace *order[TX_M_PLACES];
  int n = 0;
  tx_m_close(tx_m_stack(), 0, now);
#if defined(_WIN32)
  { PROCESS_MEMORY_COUNTERS mc; IO_COUNTERS io;
    if (GetProcessMemoryInfo(GetCurrentProcess(), &mc, sizeof mc)) peak = (long long)mc.PeakWorkingSetSize;
    if (GetProcessIoCounters(GetCurrentProcess(), &io)) { rd = (long long)io.ReadTransferCount; wr = (long long)io.WriteTransferCount; } }
#elif defined(__EMSCRIPTEN__)
  peak = (long long)emscripten_get_heap_size();           /* the memory only grows, so its size is its peak */
#else
  { struct rusage u;
    if (getrusage(RUSAGE_SELF, &u) == 0) {
#  ifdef __APPLE__
      peak = (long long)u.ru_maxrss;
#  else
      peak = (long long)u.ru_maxrss * 1024;
#  endif
    }
    FILE *io = fopen("/proc/self/io", "r");              /* Linux: bytes this program's reads and writes moved */
    if (io) {
      char line[128]; unsigned long long v;
      while (fgets(line, sizeof line, io)) {
        if (sscanf(line, "rchar: %llu", &v) == 1) rd = (long long)v;
        if (sscanf(line, "wchar: %llu", &v) == 1) wr = (long long)v;
      }
      fclose(io);
    } }
#endif
  for (int i = 0; i < TX_M_PLACES; i++) {                /* by time in itself, most first */
    if (!tx_mplaces[i].name) continue;
    int j = n++;
    while (j > 0 && order[j - 1]->self < tx_mplaces[i].self) { order[j] = order[j - 1]; j--; }
    order[j] = &tx_mplaces[i];
  }
  free(tx_mmain.f); tx_mmain.f = NULL; tx_mmain.cap = 0;
  fflush(stdout);
  fprintf(stderr, "\n%10s %10s %10s %10s %10s %10s  %s\n", "calls", "self ms", "total ms", "waited ms", "allocs", "KB", "where");
  for (int i = 0; i < n && i < 30; i++) {
    tx_mplace *p = order[i];
    fprintf(stderr, "%10llu %10.3f %10.3f %10.3f %10llu %10.1f  %.*s\n", (unsigned long long)p->calls, (double)p->self / 1e6, (double)p->total / 1e6,
            (double)p->waited / 1e6, (unsigned long long)p->allocs, (double)p->bytes / 1024, p->len, p->name);
  }
  if (n > 30) fprintf(stderr, "(%d more in the saved file)\n", n - 30);
  fprintf(stderr, "wall %.3f ms, cpu %.3f ms", (double)wall / 1e6, cpu * 1e3);
  if (peak >= 0) fprintf(stderr, ", peak memory %.1f MB", (double)peak / 1048576);
  if (rd >= 0) fprintf(stderr, ", read %.1f KB, written %.1f KB", (double)rd / 1024, (double)wr / 1024);
  if (tx_m_sent || tx_m_received) fprintf(stderr, ", network sent %.1f KB, received %.1f KB", (double)tx_m_sent / 1024, (double)tx_m_received / 1024);
  fputc('\n', stderr);
  const char *path = getenv("TEXEL_MEASURE_OUT");
#ifdef __EMSCRIPTEN__
  path = "/tmp/texel-measure.json";                       /* in the module's own files; copied out under node below */
#endif
  FILE *f = path && *path ? fopen(path, "w") : NULL;
  if (!f) return;
  fprintf(f, "{\"wall_ns\":%llu,\"cpu_ns\":%llu,\"peak_bytes\":%lld,\"read_bytes\":%lld,\"written_bytes\":%lld,\"sent_bytes\":%llu,\"received_bytes\":%llu,\"places\":[",
          (unsigned long long)wall, (unsigned long long)(cpu * 1e9), peak, rd, wr, (unsigned long long)tx_m_sent, (unsigned long long)tx_m_received);
  for (int i = 0; i < n; i++) {
    tx_mplace *p = order[i];
    fputs(i ? ",\n{\"name\":\"" : "\n{\"name\":\"", f);
    for (int k = 0; k < p->len; k++) {
      unsigned char c = (unsigned char)p->name[k];
      if (c == '"' || c == '\\') fputc('\\', f);
      if (c >= 32) fputc(c, f);
    }
    fprintf(f, "\",\"calls\":%llu,\"self_ns\":%llu,\"total_ns\":%llu,\"waited_ns\":%llu,\"allocs\":%llu,\"bytes\":%llu}", (unsigned long long)p->calls,
            (unsigned long long)p->self, (unsigned long long)p->total, (unsigned long long)p->waited, (unsigned long long)p->allocs, (unsigned long long)p->bytes);
  }
  fputs("\n]}\n", f);
  fclose(f);
#ifdef __EMSCRIPTEN__
  emscripten_run_script("if (typeof process !== 'undefined' && process.env.TEXEL_MEASURE_OUT)"
                        " require('fs').writeFileSync(process.env.TEXEL_MEASURE_OUT, FS.readFile('/tmp/texel-measure.json'));");
#endif
}
#endif
static inline void tx_m_begin(void) { tx_m_started = tx_m_now(); atexit(tx_m_report); }
#ifdef TX_TASKS
/* resuming a task switches to its frames; what ran until it suspends again is waiting, for both sides */
static inline void tx_fib_resume_measured(uint64_t h) {
  tx_fib *f = (tx_fib *)(uintptr_t)h;
  if (!f->measured && !(f->measured = calloc(1, sizeof(tx_mstack)))) abort();
  tx_mstack *back = tx_mcur, *mine = (tx_mstack *)f->measured;
  uint64_t from = tx_m_now();
  if (mine->n && mine->left_at) mine->f[mine->n - 1].waited += from - mine->left_at;
  tx_mcur = mine;
  tx_fib_resume(h);
  tx_mcur = back;
  uint64_t to = tx_m_now();
  mine->left_at = to;
  tx_mstack *s = tx_m_stack();
  if (s->n) s->f[s->n - 1].waited += to - from;
}
#define tx_fib_resume(h) tx_fib_resume_measured(h)
static inline void tx_fib_idle_measured(int32_t ms) {     /* nothing to run: the scheduler sleeps */
  uint64_t from = tx_m_now();
  tx_fib_idle(ms);
  tx_mstack *s = tx_m_stack();
  if (s->n) s->f[s->n - 1].waited += tx_m_now() - from;
}
#define tx_fib_idle(ms) tx_fib_idle_measured(ms)
#endif
#define TX_M_ALLOC(bytes) tx_m_alloc(bytes)
#define TX_M_THREAD_END() (free(tx_mmain.f), tx_mmain.f = NULL, tx_mmain.n = tx_mmain.cap = 0)
#else
#define TX_M_ALLOC(bytes) ((void)0)
#define TX_M_THREAD_END() ((void)0)
#endif

/* ---- -DTX_STATS (texelc run --stats): count what the program makes the runtime do, print it at exit. Free when off.
 * The counters are plain longs, not atomic: with threads the totals are approximate. ---- */
#ifdef TX_STATS
enum { TXS_OBJ, TXS_STR, TXS_BYTES, TXS_RETAIN, TXS_RELEASE, TXS_FREE, TXS_ALLOC, TXS_GROW, TXS_ARITH, TXS_BOUNDS, TXS_CAND, TXS_COLLECT, TXS_VISIT, TXS_N };
TX_RT_VAR(long tx_st[TXS_N]);
#define TX_STAT(i) (tx_st[i]++)
#define TX_STAT_ADD(i, n) (tx_st[i] += (long)(n))
TX_RT_API void tx_stats_report(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_stats_report(void) {
  fflush(stdout);
  fprintf(stderr, "texel stats:\n");
  fprintf(stderr, "  objects made      %12ld   (strings %ld, %ld bytes)\n", tx_st[TXS_OBJ], tx_st[TXS_STR], tx_st[TXS_BYTES]);
  fprintf(stderr, "  retains           %12ld\n  releases          %12ld\n  objects freed     %12ld\n", tx_st[TXS_RETAIN], tx_st[TXS_RELEASE], tx_st[TXS_FREE]);
  fprintf(stderr, "  alloc() calls     %12ld\n  array growths     %12ld\n", tx_st[TXS_ALLOC], tx_st[TXS_GROW]);
  fprintf(stderr, "  cycle candidates  %12ld\n  collections       %12ld\n  nodes walked      %12ld   (by the cycle collector)\n", tx_st[TXS_CAND], tx_st[TXS_COLLECT], tx_st[TXS_VISIT]);
  fprintf(stderr, "  checked arithmetic %11ld   (+ - * with an overflow check)\n  bounds checks     %12ld   (array and string indexing)\n", tx_st[TXS_ARITH], tx_st[TXS_BOUNDS]);
}
#endif
#if TX_RT_BODIES
__attribute__((constructor)) TX_RT_DEF void tx_stats_init(void) { atexit(tx_stats_report); }
#endif
#else
#define TX_STAT(i) ((void)0)
#define TX_STAT_ADD(i, n) ((void)0)
#endif

/* alloc(T, n): zeroed memory; calloc itself rejects n * size overflow. alloc(T, 0) is a valid pointer. */
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Walloc-size-larger-than="  /* a constant too-large count is a texel abort, not a C error */
#endif
static inline void *tx_alloc(size_t n, size_t size, const char *loc) {
  void *p = calloc(n ? n : 1, size ? size : 1);
  TX_STAT(TXS_ALLOC);
  TX_M_ALLOC(n * size);
  if (!p) tx_panic("out of memory", loc);
  return p;
}
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic pop
#endif

/* ---- checked `as`: the value must exist in the type it is converted to ---- */
#define TX_CVT_MSG "`as` would change the value (write `as%` to wrap)"
static inline int64_t tx_cvt_s(int64_t v, int64_t lo, uint64_t hi, const char *loc) {
  if (v < lo || (v >= 0 && (uint64_t)v > hi)) tx_panic(TX_CVT_MSG, loc);
  return v; }
static inline uint64_t tx_cvt_u(uint64_t v, uint64_t hi, const char *loc) {
  if (v > hi) tx_panic(TX_CVT_MSG, loc);
  return v; }

/* ---- signed integers narrower than 64 bits ---- */
#if (defined(__GNUC__) || defined(__clang__)) && !defined(TX_PORTABLE) && !defined(__TINYC__)
/* the compiler's overflow built-ins: one add and one jump on overflow */
#define TX_SIGNED_NARROW(N, T, MIN, MAX, BITS)                                          \
  static inline T tx_add_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);           \
    T r; if (TX_UNLIKELY(__builtin_add_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; } \
  static inline T tx_sub_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);           \
    T r; if (TX_UNLIKELY(__builtin_sub_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; } \
  static inline T tx_mul_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);           \
    T r; if (TX_UNLIKELY(__builtin_mul_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; }
#else
/* compute in int64_t and range-check */
#define TX_SIGNED_NARROW(N, T, MIN, MAX, BITS)                                          \
  static inline T tx_add_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);                               \
    int64_t r = (int64_t)a + (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }                                                                      \
  static inline T tx_sub_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);                               \
    int64_t r = (int64_t)a - (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }                                                                      \
  static inline T tx_mul_##N(T a, T b, const char *loc) { TX_STAT(TXS_ARITH);                               \
    int64_t r = (int64_t)a * (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }
#endif

/* ---- operations shared by every signed width ---- */
#define TX_SIGNED_COMMON(N, T, MIN, MAX, BITS)                                          \
  static inline T tx_div_##N(T a, T b, const char *loc) {                               \
    if (b == 0) tx_panic("division by zero", loc);                                      \
    if (a == (MIN) && b == -1) tx_panic("integer overflow", loc);                       \
    return (T)(a / b); }                                                                \
  static inline T tx_mod_##N(T a, T b, const char *loc) {                               \
    if (b == 0) tx_panic("division by zero", loc);                                      \
    if (a == (MIN) && b == -1) tx_panic("integer overflow", loc);                       \
    return (T)(a % b); }                                                                \
  static inline T tx_neg_##N(T a, const char *loc) {                                    \
    if (a == (MIN)) tx_panic("integer overflow", loc);                                  \
    return (T)(-a); }                                                                   \
  static inline T tx_shl_##N(T a, int64_t n, const char *loc) {                         \
    if (n < 0 || n >= (BITS)) tx_panic("shift count out of range", loc);                \
    if (a < 0) tx_panic("left shift of a negative value", loc);                         \
    if (a > (T)((MAX) >> n)) tx_panic("integer overflow", loc);                         \
    return (T)(a << n); }                                                               \
  static inline T tx_shr_##N(T a, int64_t n, const char *loc) {                         \
    if (n < 0 || n >= (BITS)) tx_panic("shift count out of range", loc);                \
    return (T)(a >> n); }

TX_SIGNED_NARROW(i8, int8_t, INT8_MIN, INT8_MAX, 8)
TX_SIGNED_COMMON(i8, int8_t, INT8_MIN, INT8_MAX, 8)
TX_SIGNED_NARROW(i16, int16_t, INT16_MIN, INT16_MAX, 16)
TX_SIGNED_COMMON(i16, int16_t, INT16_MIN, INT16_MAX, 16)
TX_SIGNED_NARROW(i32, int32_t, INT32_MIN, INT32_MAX, 32)
TX_SIGNED_COMMON(i32, int32_t, INT32_MIN, INT32_MAX, 32)
TX_SIGNED_COMMON(i64, int64_t, INT64_MIN, INT64_MAX, 64)

/* ---- int64_t add/sub/mul: built-ins when available, portable checks otherwise ---- */
/* Functions a library exports to other languages (see `texel build --lib`). */
#if defined(_WIN32)
#define TX_EXPORT __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define TX_EXPORT __attribute__((visibility("default")))
#else
#define TX_EXPORT
#endif

/* Generated helpers a program may not use; only a warning-silencer, never behaviour. */
#if (defined(__GNUC__) || defined(__clang__)) && !defined(TX_PORTABLE)
#define TX_UNUSED __attribute__((unused))
#else
#define TX_UNUSED
#endif

#if (defined(__GNUC__) || defined(__clang__)) && !defined(TX_PORTABLE)
static inline int64_t tx_add_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  int64_t r; if (TX_UNLIKELY(__builtin_add_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; }
static inline int64_t tx_sub_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  int64_t r; if (TX_UNLIKELY(__builtin_sub_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; }
static inline int64_t tx_mul_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  int64_t r; if (TX_UNLIKELY(__builtin_mul_overflow(a, b, &r))) tx_panic("integer overflow", loc); return r; }
#else
static inline int64_t tx_add_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) tx_panic("integer overflow", loc);
  return a + b; }
static inline int64_t tx_sub_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) tx_panic("integer overflow", loc);
  return a - b; }
static inline int64_t tx_mul_i64(int64_t a, int64_t b, const char *loc) { TX_STAT(TXS_ARITH);
  if (a > 0) { if (b > 0 ? a > INT64_MAX / b : b < INT64_MIN / a) tx_panic("integer overflow", loc); }
  else { if (b > 0 ? a < INT64_MIN / b : (a != 0 && b < INT64_MAX / a)) tx_panic("integer overflow", loc); }
  return a * b; }
#endif

/* What a loop asks once, before running without checks: the same sums, noting instead of panicking when int64 is too small. */
TX_UNUSED static inline int64_t tx_rng_add(int64_t a, int64_t b, bool *ok) {
  if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) { *ok = false; return 0; }
  return a + b; }
TX_UNUSED static inline int64_t tx_rng_sub(int64_t a, int64_t b, bool *ok) {
  if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) { *ok = false; return 0; }
  return a - b; }
TX_UNUSED static inline int64_t tx_rng_mul(int64_t a, int64_t b, bool *ok) {
  if (a > 0 ? (b > 0 ? a > INT64_MAX / b : b < INT64_MIN / a) : (b > 0 ? a < INT64_MIN / b : (a != 0 && b < INT64_MAX / a))) {
    *ok = false; return 0; }
  return a * b; }

/* ---- unsigned integers: + - * wrap in plain C; the rest need checks ---- */
#define TX_UNSIGNED(N, T, BITS)                                                         \
  static inline T tx_div_##N(T a, T b, const char *loc) {                               \
    if (b == 0) tx_panic("division by zero", loc);                                      \
    return (T)(a / b); }                                                                \
  static inline T tx_mod_##N(T a, T b, const char *loc) {                               \
    if (b == 0) tx_panic("division by zero", loc);                                      \
    return (T)(a % b); }                                                                \
  static inline T tx_shl_##N(T a, int64_t n, const char *loc) {                         \
    if (n < 0 || n >= (BITS)) tx_panic("shift count out of range", loc);                \
    return (T)(a << n); }                                                               \
  static inline T tx_shr_##N(T a, int64_t n, const char *loc) {                         \
    if (n < 0 || n >= (BITS)) tx_panic("shift count out of range", loc);                \
    return (T)(a >> n); }

TX_UNSIGNED(u8, uint8_t, 8)
TX_UNSIGNED(u16, uint16_t, 16)
TX_UNSIGNED(u32, uint32_t, 32)
TX_UNSIGNED(u64, uint64_t, 64)

/* ---- saturating + - * (`+|` `-|` `*|`): the result stops at the type's minimum or maximum ---- */
#define TX_SAT_SIGNED(N, T, MIN, MAX)                                                   \
  static inline T tx_sadd_##N(T a, T b, TX_UNUSED_LOC) { int64_t r = (int64_t)a + (int64_t)b; return r < (MIN) ? (T)(MIN) : r > (MAX) ? (T)(MAX) : (T)r; } \
  static inline T tx_ssub_##N(T a, T b, TX_UNUSED_LOC) { int64_t r = (int64_t)a - (int64_t)b; return r < (MIN) ? (T)(MIN) : r > (MAX) ? (T)(MAX) : (T)r; } \
  static inline T tx_smul_##N(T a, T b, TX_UNUSED_LOC) { int64_t r = (int64_t)a * (int64_t)b; return r < (MIN) ? (T)(MIN) : r > (MAX) ? (T)(MAX) : (T)r; }
#define TX_SAT_UNSIGNED(N, T, MAX)                                                      \
  static inline T tx_sadd_##N(T a, T b, TX_UNUSED_LOC) { uint64_t r = (uint64_t)a + (uint64_t)b; return (r < (uint64_t)a || r > (MAX)) ? (T)(MAX) : (T)r; } \
  static inline T tx_ssub_##N(T a, T b, TX_UNUSED_LOC) { return a < b ? (T)0 : (T)(a - b); } \
  static inline T tx_smul_##N(T a, T b, TX_UNUSED_LOC) { return (a != 0 && (uint64_t)b > (uint64_t)(MAX) / (uint64_t)a) ? (T)(MAX) : (T)((uint64_t)a * (uint64_t)b); }
#define TX_UNUSED_LOC const char *loc_unused
TX_SAT_SIGNED(i8, int8_t, INT8_MIN, INT8_MAX)
TX_SAT_SIGNED(i16, int16_t, INT16_MIN, INT16_MAX)
TX_SAT_SIGNED(i32, int32_t, INT32_MIN, INT32_MAX)
TX_SAT_UNSIGNED(u8, uint8_t, UINT8_MAX)
TX_SAT_UNSIGNED(u16, uint16_t, UINT16_MAX)
TX_SAT_UNSIGNED(u32, uint32_t, UINT32_MAX)
TX_SAT_UNSIGNED(u64, uint64_t, UINT64_MAX)
static inline int64_t tx_sadd_i64(int64_t a, int64_t b, TX_UNUSED_LOC) {
  if (b > 0 && a > INT64_MAX - b) return INT64_MAX;
  if (b < 0 && a < INT64_MIN - b) return INT64_MIN;
  return a + b; }
static inline int64_t tx_ssub_i64(int64_t a, int64_t b, TX_UNUSED_LOC) {
  if (b < 0 && a > INT64_MAX + b) return INT64_MAX;
  if (b > 0 && a < INT64_MIN + b) return INT64_MIN;
  return a - b; }
static inline int64_t tx_smul_i64(int64_t a, int64_t b, TX_UNUSED_LOC) {
  int ov;
  if (a > 0) ov = b > 0 ? a > INT64_MAX / b : b < INT64_MIN / a;
  else ov = b > 0 ? a < INT64_MIN / b : (a != 0 && b < INT64_MAX / a);
  if (ov) return ((a < 0) != (b < 0)) ? INT64_MIN : INT64_MAX;
  return a * b; }

/* ---- float -> integer: abort on NaN or when the truncated value does not fit ---- */
#define TX_F2I_SMALL(N, T, MIN, MAX)                                                    \
  static inline T tx_f2i_##N(double x, const char *loc) {                               \
    if (!(x > (double)(MIN) - 1.0 && x < (double)(MAX) + 1.0)) tx_panic("float does not fit the integer type", loc); \
    return (T)x; }
TX_F2I_SMALL(i8, int8_t, INT8_MIN, INT8_MAX)
TX_F2I_SMALL(i16, int16_t, INT16_MIN, INT16_MAX)
TX_F2I_SMALL(i32, int32_t, INT32_MIN, INT32_MAX)
TX_F2I_SMALL(u8, uint8_t, 0, UINT8_MAX)
TX_F2I_SMALL(u16, uint16_t, 0, UINT16_MAX)
TX_F2I_SMALL(u32, uint32_t, 0, UINT32_MAX)
static inline int64_t tx_f2i_i64(double x, const char *loc) {
  if (!(x >= -9223372036854775808.0 && x < 9223372036854775808.0)) tx_panic("float does not fit the integer type", loc);
  return (int64_t)x; }
static inline uint64_t tx_f2i_u64(double x, const char *loc) {
  if (!(x > -1.0 && x < 18446744073709551616.0)) tx_panic("float does not fit the integer type", loc);
  return (uint64_t)x; }

/* ---- `int` (ptrdiff_t) and `usize` (size_t): 64 bits on desktops, 32 on wasm, 32-bit ARM and microcontrollers ---- */
#if PTRDIFF_MAX == INT64_MAX
#define TX_ISIZE_FWD(F, R, ARGS, CALL) static inline R F ARGS { return CALL; }
TX_ISIZE_FWD(tx_add_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, const char *loc), (ptrdiff_t)tx_add_i64(a, b, loc))
TX_ISIZE_FWD(tx_sub_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, const char *loc), (ptrdiff_t)tx_sub_i64(a, b, loc))
TX_ISIZE_FWD(tx_mul_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, const char *loc), (ptrdiff_t)tx_mul_i64(a, b, loc))
TX_ISIZE_FWD(tx_sadd_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, TX_UNUSED_LOC), (ptrdiff_t)tx_sadd_i64(a, b, loc_unused))
TX_ISIZE_FWD(tx_ssub_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, TX_UNUSED_LOC), (ptrdiff_t)tx_ssub_i64(a, b, loc_unused))
TX_ISIZE_FWD(tx_smul_isize, ptrdiff_t, (ptrdiff_t a, ptrdiff_t b, TX_UNUSED_LOC), (ptrdiff_t)tx_smul_i64(a, b, loc_unused))
TX_ISIZE_FWD(tx_f2i_isize, ptrdiff_t, (double x, const char *loc), (ptrdiff_t)tx_f2i_i64(x, loc))
#else
TX_SIGNED_NARROW(isize, ptrdiff_t, PTRDIFF_MIN, PTRDIFF_MAX, 32)
TX_SAT_SIGNED(isize, ptrdiff_t, PTRDIFF_MIN, PTRDIFF_MAX)
TX_F2I_SMALL(isize, ptrdiff_t, PTRDIFF_MIN, PTRDIFF_MAX)
#endif
TX_SIGNED_COMMON(isize, ptrdiff_t, PTRDIFF_MIN, PTRDIFF_MAX, (int)(sizeof(ptrdiff_t) * 8))
TX_UNSIGNED(usize, size_t, (int)(sizeof(size_t) * 8))
TX_SAT_UNSIGNED(usize, size_t, SIZE_MAX)
static inline size_t tx_f2i_usize(double x, const char *loc) {
  uint64_t v = tx_f2i_u64(x, loc);
  if (v > SIZE_MAX) tx_panic("float does not fit the integer type", loc);
  return (size_t)v; }
/* does an int64 sum of a range test fit `int`? */
static inline bool tx_rng_isize(int64_t v) { return sizeof(ptrdiff_t) >= 8 || (v >= PTRDIFF_MIN && v <= PTRDIFF_MAX); }

/* ---- output ---- */
/* Output goes to stdout, or into the innermost string being built by an interpolation. */
typedef struct { char *p; size_t n, cap; } tx_buf;
TX_RT_VARI(TX_TLS tx_buf *tx_sinks, NULL);
TX_RT_VARI(TX_TLS size_t tx_nsinks, 0);
TX_RT_VARI(TX_TLS size_t tx_capsinks, 0);
static inline void tx_put(const char *p, size_t n) {
  if (!tx_nsinks) { fwrite(p, 1, n, stdout); return; }
  tx_buf *b = &tx_sinks[tx_nsinks - 1];
  if (b->n + n + 1 > b->cap) {
    size_t cap = b->cap ? b->cap : 32;
    while (b->n + n + 1 > cap) cap *= 2;
    char *np = (char *)realloc(b->p, cap);
    if (!np) { fputs("texel: out of memory\n", stderr); exit(101); }
    b->p = np; b->cap = cap;
  }
  if (n) memcpy(b->p + b->n, p, n);
  b->n += n;
}
static inline void tx_write_str(tx_str s) { tx_put(s.p, s.n); }
static inline void tx_write_fmt(const char *f, ...) {
  char tmp[400];
  va_list ap; va_start(ap, f);
  int n = vsnprintf(tmp, sizeof tmp, f, ap);
  va_end(ap);
  if (n >= (int)sizeof tmp) {                    /* a very long float: format again at full size */
    char *big = (char *)malloc((size_t)n + 1);
    if (!big) { fputs("texel: out of memory\n", stderr); exit(101); }
    va_start(ap, f); vsnprintf(big, (size_t)n + 1, f, ap); va_end(ap);
    tx_put(big, (size_t)n); free(big);
  } else if (n > 0) tx_put(tmp, (size_t)n);
}
/* Integers are written by hand: printf spends most of its time reading the format. */
static inline void tx_write_digits(uint64_t v, int neg) {
  char tmp[24];
  char *e = tmp + sizeof tmp, *p = e;
  do { *--p = (char)('0' + v % 10); v /= 10; } while (v);
  if (neg) *--p = '-';
  tx_put(p, (size_t)(e - p));
}
static inline void tx_write_i64(int64_t v) { tx_write_digits(v < 0 ? 0 - (uint64_t)v : (uint64_t)v, v < 0); }
static inline void tx_write_u64(uint64_t v) { tx_write_digits(v, 0); }
static inline void tx_write_f64(double v, int digits) {
  if (digits >= 0) tx_write_fmt("%.*f", digits, v); else tx_write_fmt("%g", v); }
static inline void tx_write_bool(bool b) { if (b) tx_put("true", 4); else tx_put("false", 5); }
static inline void tx_newline(void) { tx_put("\n", 1); }

/* texel treats C's int and short as int32_t and int16_t (c.int is int32_t): fail here, not as a wrong call, where they are not */
_Static_assert(sizeof(int) == 4 && sizeof(short) == 2, "texel: int must be 32 bits and short 16 bits on this target");

/* ---- counted objects (classes). Naive, non-atomic reference counting.
 * An object starts with count 1 (owned by whoever received it). At 0, tx_release_ calls its drop
 * function, which releases the references the object itself holds; the memory is freed once no
 * weak reference can look at it either. `weak` counts the weak references (tx_weak_retain), plus
 * one while the drop runs, so an object holding a weak reference to itself is safe.
 * Drops triggered while a drop is running are queued, so freeing a long chain never recurses.
 *
 * Reference cycles are found by a cycle collector (synchronous trial deletion, Bacon and Rajan 2001; docs/CYCLES.md). The flags it needs
 * live in the high bits of `weak`; the weak count is the low bits, and `weak == 0` still means "no weak reference
 * and no flag", which is when the memory may be freed. */
typedef struct tx_obj { int32_t rc; int32_t weak; void (*drop)(void *); unsigned ci : 28; unsigned sc : 4; int32_t cls; } tx_obj;   /* ci: where the object is in the candidate list; sc: which free list its memory goes back to (0: free()); cls: class number, for method dispatch */
#define TX_F_BUF   0x40000000   /* is in the candidate list */
#define TX_F_DEAD  0x20000000   /* its count reached 0 while in the list: dropped already, the collector frees the memory */
#define TX_F_DYING 0x10000000   /* garbage found by the collector, being dropped */
#define TX_F_GRAY  0x08000000   /* the collector's colours (trial deletion) */
#define TX_F_WHITE 0x04000000
#define TX_F_COLOR (TX_F_GRAY | TX_F_WHITE)

/* Objects alive now. The leak check (-DTX_LEAKCHECK) needs one count for the whole program; otherwise only collect_cycles()
 * reads it, and each thread counts for itself: a shared atomic made every allocation and free fight over one cache line. */
#ifdef TX_LEAKCHECK
TX_RT_VARI(tx_counter tx_live, 0);
#else
TX_RT_VARI(TX_TLS long tx_live, 0);
#endif
TX_RT_VARI(TX_TLS void **tx_pending, NULL);
TX_RT_VARI(TX_TLS size_t tx_npending, 0);
TX_RT_VARI(TX_TLS size_t tx_cappending, 0);
TX_RT_VARI(TX_TLS int tx_in_drop, 0);
/* the cycle collector's per-thread state (see tx_collect) */
TX_RT_VARI(TX_TLS tx_obj **tx_cand, NULL);
TX_RT_VARI(TX_TLS size_t tx_ncand, 0);
TX_RT_VARI(TX_TLS size_t tx_capcand, 0);
#ifndef TX_GCLIMIT
#  define TX_GCLIMIT 1024
#endif
#define TX_GCMAX ((size_t)1 << 22)      /* the most candidates to wait for, however little the last collections found */
TX_RT_VARI(TX_TLS size_t tx_cand_limit, TX_GCLIMIT);
TX_RT_VARI(TX_TLS int tx_collecting, 0);
TX_RT_VARI(TX_TLS tx_obj **tx_gs, NULL);
TX_RT_VARI(TX_TLS tx_obj **tx_gb, NULL);
TX_RT_VARI(TX_TLS tx_obj **tx_gw, NULL); /* work stacks: scan, black; the white list */
TX_RT_VARI(TX_TLS size_t tx_gsn, 0);
TX_RT_VARI(TX_TLS size_t tx_gscap, 0);
TX_RT_VARI(TX_TLS size_t tx_gbn, 0);
TX_RT_VARI(TX_TLS size_t tx_gbcap, 0);
TX_RT_VARI(TX_TLS size_t tx_gwn, 0);
TX_RT_VARI(TX_TLS size_t tx_gwcap, 0);
/* An object that dies while in the candidate list is taken out of it again, so its memory is freed at once: it knows its place (`ci`), so this
 * costs nothing however long the list is (searching for it made a tree-building program three times slower). A removed entry leaves a NULL. */
TX_RT_API int tx_cand_remove(void *o);
#if TX_RT_BODIES
TX_RT_DEF int tx_cand_remove(void *o) {
  size_t i = (size_t)((tx_obj *)o)->ci;
  if (i < tx_ncand && tx_cand[i] == o) {
    tx_cand[i] = NULL;
    while (tx_ncand && !tx_cand[tx_ncand - 1]) tx_ncand--;
    return 1;
  }
  return 0;
}
#endif

/* Per-thread buffers are freed when their thread ends. C has no thread-local destructors, so the first time a thread grows one it
 * registers with the platform (a pthread key on POSIX, a fiber-local-storage callback on Windows), which calls tx_thread_free. */
/* Whether small objects have an allocator of their own (see `tx_new_raw`). */
#if !defined(TX_NO_SMALL_ALLOC) && !defined(TX_HAS_ASAN) && !defined(__SANITIZE_ADDRESS__)
#  define TX_SM_MAX 128
#endif
#ifdef TX_THREADS
#  ifdef TX_SM_MAX
TX_RT_API void tx_sm_thread_end(void);
#  endif
TX_RT_API void tx_thread_free(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_thread_free(void) {
  for (size_t i = 0; i < tx_capsinks; i++) free(tx_sinks[i].p);
  free(tx_sinks); tx_sinks = NULL; tx_nsinks = tx_capsinks = 0;
  free(tx_pending); tx_pending = NULL; tx_npending = tx_cappending = 0;
  free(tx_cand); tx_cand = NULL; tx_ncand = tx_capcand = 0;
  free(tx_gs); free(tx_gb); free(tx_gw); tx_gs = tx_gb = tx_gw = NULL; tx_gsn = tx_gscap = tx_gbn = tx_gbcap = tx_gwn = tx_gwcap = 0;
#ifdef TX_SM_MAX
  tx_sm_thread_end();
#endif
}
#endif
TX_RT_VAR(TX_TLS int tx_thread_registered);
#  ifdef _WIN32
#    ifndef WIN32_LEAN_AND_MEAN
#      define WIN32_LEAN_AND_MEAN
#    endif
#    ifndef NOMINMAX
#      define NOMINMAX
#    endif
#    include <windows.h>
TX_RT_VARI(DWORD tx_fls, FLS_OUT_OF_INDEXES);
TX_RT_VARI(INIT_ONCE tx_fls_once, INIT_ONCE_STATIC_INIT);
TX_RT_API VOID NTAPI tx_fls_callback(PVOID p);
#if TX_RT_BODIES
TX_RT_DEF VOID NTAPI tx_fls_callback(PVOID p) { (void)p; tx_thread_free(); }
#endif
TX_RT_API BOOL CALLBACK tx_fls_init(PINIT_ONCE o, PVOID a, PVOID *c);
#if TX_RT_BODIES
TX_RT_DEF BOOL CALLBACK tx_fls_init(PINIT_ONCE o, PVOID a, PVOID *c) { (void)o; (void)a; (void)c; tx_fls = FlsAlloc(tx_fls_callback); return TRUE; }
#endif
#    if defined(TX_LIB) && defined(__GNUC__)
/* A host may unload a library (FreeLibrary, dlclose) while a thread that called it lives on: when that thread ends, nothing here must be
 * called. */
__attribute__((destructor)) static void tx_lib_unload(void) { if (tx_fls != FLS_OUT_OF_INDEXES) FlsFree(tx_fls); }
#    endif
static inline void tx_thread_register(void) {
  if (tx_thread_registered) return;
  InitOnceExecuteOnce(&tx_fls_once, tx_fls_init, NULL, NULL);
  FlsSetValue(tx_fls, (PVOID)1);
  tx_thread_registered = 1;
}
#  else
#    include <pthread.h>
TX_RT_VAR(pthread_key_t tx_tkey);
TX_RT_VARI(pthread_once_t tx_tonce, PTHREAD_ONCE_INIT);
TX_RT_VAR(int tx_tkey_made);
TX_RT_API void tx_tkey_destroy(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_tkey_destroy(void *p) { (void)p; tx_thread_free(); }
#endif
TX_RT_API void tx_tkey_init(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_tkey_init(void) { tx_tkey_made = pthread_key_create(&tx_tkey, tx_tkey_destroy) == 0; }
#endif
#    if defined(TX_LIB) && defined(__GNUC__)
/* A host may unload a library (dlclose) while a thread that called it lives on: when that thread ends, nothing here must be called. */
__attribute__((destructor)) static void tx_lib_unload(void) { if (tx_tkey_made) pthread_key_delete(tx_tkey); }
#    endif
static inline void tx_thread_register(void) {
  if (tx_thread_registered) return;
  pthread_once(&tx_tonce, tx_tkey_init);
  pthread_setspecific(tx_tkey, (void *)1);
  tx_thread_registered = 1;
}
#  endif
#else
static inline void tx_thread_register(void) {}
#endif

/* Starting and joining a thread (texel's raw_thread_start / raw_thread_join; std/thread builds spawn_thread on them). The new thread runs
 * fn(arg) and nothing is shared with the starter except what arg points to, which the starter must not touch until the join. */
#ifdef TX_THREADS
#ifdef TX_TASKS
#  define TX_FIB_DRAIN() tx_fib_drain()
#else
#  define TX_FIB_DRAIN() ((void)0)
#endif
typedef struct { void (*fn)(void *); void *arg;
#  ifdef _WIN32
  HANDLE h;
#  else
  pthread_t id;
#  endif
} tx_thr;
#  ifdef _WIN32
TX_RT_API DWORD WINAPI tx_thr_main(LPVOID p);
#if TX_RT_BODIES
TX_RT_DEF DWORD WINAPI tx_thr_main(LPVOID p) { tx_thr *t = (tx_thr *)p; t->fn(t->arg); TX_FIB_DRAIN(); TX_M_THREAD_END(); return 0; }
#endif
#  else
TX_RT_API void *tx_thr_main(void *p);
#if TX_RT_BODIES
TX_RT_DEF void *tx_thr_main(void *p) { tx_thr *t = (tx_thr *)p; t->fn(t->arg); TX_FIB_DRAIN(); TX_M_THREAD_END(); return NULL; }
#endif
#  endif
static inline void *tx_thread_start(void (*fn)(void *), void *arg, const char *loc) {
  tx_thr *t = (tx_thr *)malloc(sizeof *t);
  if (!t) tx_panic("out of memory", loc);
  t->fn = fn; t->arg = arg;
#  ifdef _WIN32
  t->h = CreateThread(NULL, 0, tx_thr_main, t, 0, NULL);
  if (!t->h) tx_panic("cannot start a thread", loc);
#  else
  if (pthread_create(&t->id, NULL, tx_thr_main, t) != 0) tx_panic("cannot start a thread", loc);
#  endif
  return t;
}
static inline void tx_thread_join(void *h) {
  tx_thr *t = (tx_thr *)h;
#  ifdef _WIN32
  WaitForSingleObject(t->h, INFINITE); CloseHandle(t->h);
#  else
  pthread_join(t->id, NULL);
#  endif
  free(t);
}
#endif

/* A mailbox: a queue of messages between threads (std/thread's Mailbox[T], reached through texel's rt_call). A message is a pointer to a
 * texel object that the sender made and no longer touches; the receiver takes it after the lock, so the non-atomic counts inside it
 * are never used by two threads at once. The mailbox itself is shared and counted with an atomic; `drop` releases messages that are
 * still queued when the last handle goes. */
#ifdef TX_THREADS
typedef struct {
#  ifdef _WIN32
  CRITICAL_SECTION m; CONDITION_VARIABLE c;
#  else
  pthread_mutex_t m; pthread_cond_t c;
#  endif
  void **q; size_t head, len, cap;
  int closed;
  void (*drop)(void *);
  tx_counter refs;
} tx_mbox;
#  ifdef _WIN32
#    define TX_MB_LOCK(b) EnterCriticalSection(&(b)->m)
#    define TX_MB_UNLOCK(b) LeaveCriticalSection(&(b)->m)
#    define TX_MB_WAIT(b) SleepConditionVariableCS(&(b)->c, &(b)->m, INFINITE)
#    define TX_MB_SIGNAL(b) WakeConditionVariable(&(b)->c)
#    define TX_MB_BROADCAST(b) WakeAllConditionVariable(&(b)->c)
#  else
#    define TX_MB_LOCK(b) pthread_mutex_lock(&(b)->m)
#    define TX_MB_UNLOCK(b) pthread_mutex_unlock(&(b)->m)
#    define TX_MB_WAIT(b) pthread_cond_wait(&(b)->c, &(b)->m)
#    define TX_MB_SIGNAL(b) pthread_cond_signal(&(b)->c)
#    define TX_MB_BROADCAST(b) pthread_cond_broadcast(&(b)->c)
#  endif
static inline void *tx_mbox_new(void) {
  tx_mbox *b = (tx_mbox *)calloc(1, sizeof *b);
  if (!b) tx_panic("out of memory", "mailbox");
#  ifdef _WIN32
  InitializeCriticalSection(&b->m); InitializeConditionVariable(&b->c);
#  else
  pthread_mutex_init(&b->m, NULL); pthread_cond_init(&b->c, NULL);
#  endif
  atomic_init(&b->refs, 1);
  return b;
}
static inline void tx_mbox_set_drop(void *h, void (*drop)(void *)) {
  tx_mbox *b = (tx_mbox *)h; TX_MB_LOCK(b); b->drop = drop; TX_MB_UNLOCK(b);
}
static inline void tx_mbox_retain(void *h) { atomic_fetch_add(&((tx_mbox *)h)->refs, 1); }
static inline void tx_mbox_release(void *h) {
  tx_mbox *b = (tx_mbox *)h;
  if (atomic_fetch_sub(&b->refs, 1) != 1) return;
  while (b->len) { void *m = b->q[b->head]; b->head = (b->head + 1) % b->cap; b->len--; if (b->drop) b->drop(m); }
  free(b->q);
#  ifdef _WIN32
  DeleteCriticalSection(&b->m);
#  else
  pthread_mutex_destroy(&b->m); pthread_cond_destroy(&b->c);
#  endif
  free(b);
}
/* 1: queued. 0: the mailbox is closed, and the caller still owns the message. */
static inline int tx_mbox_send(void *h, void *msg) {
  tx_mbox *b = (tx_mbox *)h;
  TX_MB_LOCK(b);
  if (b->closed) { TX_MB_UNLOCK(b); return 0; }
  if (b->len == b->cap) {
    size_t nc = b->cap ? b->cap * 2 : 16;
    void **nq = (void **)malloc(nc * sizeof(void *));
    if (!nq) { TX_MB_UNLOCK(b); tx_panic("out of memory", "mailbox"); }
    for (size_t i = 0; i < b->len; i++) nq[i] = b->q[(b->head + i) % b->cap];
    free(b->q); b->q = nq; b->head = 0; b->cap = nc;
  }
  b->q[(b->head + b->len) % b->cap] = msg; b->len++;
  TX_MB_SIGNAL(b);
  TX_MB_UNLOCK(b);
  return 1;
}
/* The oldest message, or NULL when there is none: waits for one first when `block`, unless the mailbox is closed. */
static inline void *tx_mbox_recv(void *h, int block) {
  tx_mbox *b = (tx_mbox *)h;
  void *m = NULL;
  TX_MB_LOCK(b);
  while (block && !b->len && !b->closed) TX_MB_WAIT(b);
  if (b->len) { m = b->q[b->head]; b->head = (b->head + 1) % b->cap; b->len--; }
  TX_MB_UNLOCK(b);
  return m;
}
/* True once the mailbox is closed and everything queued has been taken: no message can ever come. */
static inline int tx_mbox_done(void *h) {
  tx_mbox *b = (tx_mbox *)h;
  TX_MB_LOCK(b);
  int d = b->closed && !b->len;
  TX_MB_UNLOCK(b);
  return d;
}
static inline void tx_mbox_close(void *h) {
  tx_mbox *b = (tx_mbox *)h; TX_MB_LOCK(b); b->closed = 1; TX_MB_BROADCAST(b); TX_MB_UNLOCK(b);
}
#endif

#ifdef TX_LEAKCHECK
/* With -DTX_LEAKCHECK every live object is remembered with the place that allocated it, so the exit report can say where the leaked ones came
   from (a cycle shows up as a few allocation sites that never go away). A side table keyed by address: the object header does not change. */
typedef struct tx_lk { void *p; const char *loc; struct tx_lk *next; } tx_lk;
TX_RT_VAR(tx_lk *tx_lk_tab[4096]);
#  ifdef TX_THREADS
TX_RT_VARI(atomic_flag tx_lk_flag, ATOMIC_FLAG_INIT);
#    define TX_LK_LOCK() while (atomic_flag_test_and_set(&tx_lk_flag)) { }
#    define TX_LK_UNLOCK() atomic_flag_clear(&tx_lk_flag)
#  else
#    define TX_LK_LOCK() ((void)0)
#    define TX_LK_UNLOCK() ((void)0)
#  endif
#  define TX_LK_SLOT(p) (((uintptr_t)(p) >> 4) & 4095)
TX_RT_API void tx_lk_add(void *p, const char *loc);
#if TX_RT_BODIES
TX_RT_DEF void tx_lk_add(void *p, const char *loc) {
  tx_lk *e = (tx_lk *)malloc(sizeof(tx_lk));
  if (!e) return;
  e->p = p; e->loc = loc;
  TX_LK_LOCK();
  e->next = tx_lk_tab[TX_LK_SLOT(p)]; tx_lk_tab[TX_LK_SLOT(p)] = e;
  TX_LK_UNLOCK();
}
#endif
TX_RT_API void tx_lk_del(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_lk_del(void *p) {
  TX_LK_LOCK();
  for (tx_lk **q = &tx_lk_tab[TX_LK_SLOT(p)]; *q; q = &(*q)->next)
    if ((*q)->p == p) { tx_lk *e = *q; *q = e->next; free(e); break; }
  TX_LK_UNLOCK();
}
#endif
#else
#  define tx_lk_add(p, loc) ((void)0)
#  define tx_lk_del(p) ((void)0)
#endif

/* A counted block whose header is set and whose rest is whatever malloc gave: for what is filled at once (a str). */
/* Small objects (128 bytes or less, header included) are cut from 64 KiB blocks and, once freed, kept on a list per 16-byte size for
 * the next one of that size: a few instructions where malloc takes dozens. The memory stays with the program: it is not given back to
 * the system, nor used for another size. Off under AddressSanitizer, and with -D TX_NO_SMALL_ALLOC (for Valgrind and the like), which cannot
 * see into the blocks. */
#ifdef TX_SM_MAX
#  define TX_SM_CLASSES (TX_SM_MAX / 16)
#  define TX_SM_BLOCK 65536
typedef struct tx_free { struct tx_free *next, *batch; } tx_free;
TX_RT_VAR(TX_TLS tx_free *tx_sm_list[TX_SM_CLASSES + 1]);
TX_RT_VAR(TX_TLS char *tx_sm_at);
TX_RT_VAR(TX_TLS size_t tx_sm_left);
#  ifdef TX_THREADS
/* An object freed by another thread than the one that made it joins that thread's list. So that a thread which only receives does not
 * hoard what the sender keeps asking for, a thread holding two batches of a size hands one to all, and a thread that ends hands over
 * everything it holds. */
#    define TX_SM_BATCH 256
TX_RT_VAR(TX_TLS unsigned tx_sm_count[TX_SM_CLASSES + 1]);
TX_RT_VARI(atomic_flag tx_sm_lock, ATOMIC_FLAG_INIT);
TX_RT_VAR(tx_free *tx_sm_shared[TX_SM_CLASSES + 1]);      /* batches, linked through `batch` */
TX_RT_VAR(tx_free *tx_sm_tails);                            /* unused ends of blocks: `batch` is where each one stops */
static inline void tx_sm_locked(void) { while (atomic_flag_test_and_set_explicit(&tx_sm_lock, memory_order_acquire)) {} }
static inline void tx_sm_unlock(void) { atomic_flag_clear_explicit(&tx_sm_lock, memory_order_release); }
static inline void tx_sm_give(tx_free *batch, unsigned sc) {
  tx_sm_locked();
  batch->batch = tx_sm_shared[sc];
  tx_sm_shared[sc] = batch;
  tx_sm_unlock();
}
TX_RT_API TX_NOINLINE void tx_sm_share(unsigned sc);
#    if TX_RT_BODIES
TX_RT_DEF TX_NOINLINE void tx_sm_share(unsigned sc) {
  tx_free *first = tx_sm_list[sc], *last = first;
  for (int i = 1; i < TX_SM_BATCH; i++) last = last->next;
  tx_sm_list[sc] = last->next;
  last->next = NULL;
  tx_sm_count[sc] -= TX_SM_BATCH;
  tx_sm_give(first, sc);
}
TX_RT_DEF void tx_sm_thread_end(void) {
  for (unsigned sc = 1; sc <= TX_SM_CLASSES; sc++) {
    if (tx_sm_list[sc]) tx_sm_give(tx_sm_list[sc], sc);
    tx_sm_list[sc] = NULL;
    tx_sm_count[sc] = 0;
  }
  if (tx_sm_left >= TX_SM_MAX) {
    tx_free *t = (tx_free *)tx_sm_at;
    t->batch = (tx_free *)(tx_sm_at + tx_sm_left);
    tx_sm_locked();
    t->next = tx_sm_tails;
    tx_sm_tails = t;
    tx_sm_unlock();
  }
  tx_sm_left = 0;
}
#    endif
#  endif
/* The list for size class sc is empty: a batch from another thread, or a new piece of a block. NULL when there is no memory. */
TX_RT_API TX_NOINLINE void *tx_sm_refill(unsigned sc);
#  if TX_RT_BODIES
TX_RT_DEF TX_NOINLINE void *tx_sm_refill(unsigned sc) {
  size_t n = (size_t)sc * 16;
#    ifdef TX_THREADS
  tx_thread_register();
  tx_sm_locked();
  tx_free *f = tx_sm_shared[sc];
  if (f) tx_sm_shared[sc] = f->batch;
  tx_free *t = NULL;
  if (!f && tx_sm_left < n && (t = tx_sm_tails) != NULL) tx_sm_tails = t->next;
  tx_sm_unlock();
  if (f) {
    unsigned k = 0;
    for (tx_free *q = f->next; q; q = q->next) k++;
    tx_sm_list[sc] = f->next;
    tx_sm_count[sc] = k;
    return f;
  }
  if (t) { tx_sm_left = (size_t)((char *)t->batch - (char *)t); tx_sm_at = (char *)t; }
#    endif
  if (tx_sm_left < n) {
    char *block = (char *)malloc(TX_SM_BLOCK);
    if (!block) return NULL;
    tx_sm_at = block;
    tx_sm_left = TX_SM_BLOCK;
  }
  void *p = tx_sm_at;
  tx_sm_at += n;
  tx_sm_left -= n;
  return p;
}
#  endif
static inline void *tx_sm_get(unsigned sc) {
  tx_free *f = tx_sm_list[sc];
  if (TX_UNLIKELY(!f)) return tx_sm_refill(sc);
  tx_sm_list[sc] = f->next;
#  ifdef TX_THREADS
  tx_sm_count[sc]--;
#  endif
  return f;
}
static inline void tx_sm_put(void *p, unsigned sc) {
  tx_free *f = (tx_free *)p;
  f->next = tx_sm_list[sc];
#  ifdef TX_THREADS
  if (!f->next) tx_thread_register();
  tx_sm_list[sc] = f;
  if (TX_UNLIKELY(++tx_sm_count[sc] >= 2 * TX_SM_BATCH)) tx_sm_share(sc);
#  else
  tx_sm_list[sc] = f;
#  endif
}
#endif
static inline void *tx_new_raw(size_t size, void (*drop)(void *), const char *loc) {
#ifdef TX_SM_MAX
  unsigned sc = size <= TX_SM_MAX ? (unsigned)((size + 15) / 16) : 0;
  tx_obj *o = (tx_obj *)(sc ? tx_sm_get(sc) : malloc(size));
#else
  unsigned sc = 0;
  tx_obj *o = (tx_obj *)malloc(size);
#endif
  if (TX_UNLIKELY(!o)) tx_panic("out of memory", loc);
  o->rc = 1; o->weak = 0; o->drop = drop; o->ci = 0; o->sc = sc; o->cls = 0;
  tx_live++;
  tx_lk_add(o, loc);
  TX_STAT(TXS_OBJ);
  TX_M_ALLOC(size);
  TX_STAT_ADD(TXS_BYTES, size);
  return o;
}
/* Clears only what follows the header: the C compiler turns malloc + memset of a whole block back into calloc, which is slower
 * for small ones. */
static inline void *tx_new_obj(size_t size, void (*drop)(void *), const char *loc) {
  char *o = (char *)tx_new_raw(size, drop, loc);
  memset(o + sizeof(tx_obj), 0, size - sizeof(tx_obj));
  return o;
}
static inline void *tx_new_cls(size_t size, void (*drop)(void *), int32_t cls, const char *loc) {
  tx_obj *o = (tx_obj *)tx_new_obj(size, drop, loc);
  o->cls = cls;
  return o;
}
static inline void tx_free_mem(tx_obj *o) {
  tx_live--;
  tx_lk_del(o);
  TX_STAT(TXS_FREE);
#ifdef TX_SM_MAX
  if (o->sc) { tx_sm_put(o, o->sc); return; }
#endif
  free(o);
}
static inline void tx_run_drop(void *p) {
  tx_obj *o = (tx_obj *)p;
  o->weak++;
  o->drop(o);
  if (--o->weak == 0) tx_free_mem(o);
  else if (o->weak & TX_F_BUF) {
    if (tx_cand_remove(o)) { o->weak &= ~TX_F_BUF; if (o->weak == 0) tx_free_mem(o); }
    else o->weak |= TX_F_DEAD;                                  /* the candidate list still points at it: the collector frees it */
  }
}
static inline void *tx_retain_(void *p) { if (p) { ((tx_obj *)p)->rc++; TX_STAT(TXS_RETAIN); } return p; }
/* the count reached zero: run the destructor (and, one level at a time, the destructors of what it held) */
TX_RT_API TX_NOINLINE void tx_release_slow(void *p);
#if TX_RT_BODIES
TX_RT_DEF TX_NOINLINE void tx_release_slow(void *p) {
  if (((tx_obj *)p)->weak & TX_F_DYING) return;     /* garbage the collector is dropping: it frees it itself */
  if (tx_in_drop) {
    if (tx_npending == tx_cappending) {
      tx_thread_register();
      tx_cappending = tx_cappending ? tx_cappending * 2 : 64;
      tx_pending = (void **)realloc(tx_pending, tx_cappending * sizeof(void *));
      if (!tx_pending) { fputs("texel: out of memory\n", stderr); exit(101); }
    }
    tx_pending[tx_npending++] = p;
    return;
  }
  tx_in_drop = 1;
  tx_run_drop(p);
  while (tx_npending) tx_run_drop(tx_pending[--tx_npending]);
  tx_in_drop = 0;
}
#endif
static inline void tx_release_(void *p) {
  if (!p) return;
  TX_STAT(TXS_RELEASE);
  if (TX_UNLIKELY(--((tx_obj *)p)->rc == 0)) tx_release_slow(p);
}
static inline void *tx_weak_retain(void *p) { if (p) ((tx_obj *)p)->weak++; return p; }
static inline void tx_weak_release(void *p) {
  tx_obj *o = (tx_obj *)p;
  if (o && --o->weak == 0 && o->rc == 0) tx_free_mem(o);
}
/* a new strong reference, or NULL when the object has been destroyed */
static inline void *tx_weak_get(void *p) {
  tx_obj *o = (tx_obj *)p;
  if (!o || o->rc == 0 || (o->weak & TX_F_DYING)) return NULL;
  o->rc++;
  return o;
}
/* ---- the cycle collector. A type that can be part of a reference cycle (a recursive class, an array of one, a closure that captures its own
 * owner) is released with tx_release_c_ instead of tx_release_: when the count does not reach 0 the object becomes a candidate. When enough
 * candidates have gathered, tx_collect finds the garbage among everything they reach: subtract the references that come from inside that
 * graph (mark gray), keep what still has a reference from outside (scan, black), and what is left (white) can only be reached from itself.
 * The generated drop function of such a type has a second mode: when tx_trace is set it calls tx_trace on each counted field and returns,
 * so the collector needs no per-type table. Everything uses explicit stacks: a list of a million nodes must not overflow the C stack. */
TX_RT_VARI(TX_TLS void (*tx_trace)(void *), NULL);
TX_RT_VARI(TX_TLS size_t tx_gc_seen, 0);
TX_RT_API void tx_collect(void);

#define TX_GPUSH(arr, n, cap, o) do { \
    if ((n) == (cap)) { (cap) = (cap) ? (cap) * 2 : 256; (arr) = (tx_obj **)realloc((arr), (cap) * sizeof(tx_obj *)); \
      if (!(arr)) { fputs("texel: out of memory\n", stderr); exit(101); } } \
    (arr)[(n)++] = (o); } while (0)

TX_RT_API void tx_v_gray(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_v_gray(void *p) {
  tx_obj *c = (tx_obj *)p;
  if (!c) return;
  c->rc--;
  if (!(c->weak & TX_F_GRAY)) { c->weak |= TX_F_GRAY; TX_GPUSH(tx_gs, tx_gsn, tx_gscap, c); tx_gc_seen++; }
}
#endif
TX_RT_API void tx_v_scan(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_v_scan(void *p) {
  tx_obj *c = (tx_obj *)p;
  if (c && (c->weak & TX_F_GRAY)) TX_GPUSH(tx_gs, tx_gsn, tx_gscap, c);
}
#endif
TX_RT_API void tx_v_black(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_v_black(void *p) {
  tx_obj *c = (tx_obj *)p;
  if (!c) return;
  c->rc++;
  if (c->weak & TX_F_COLOR) { c->weak &= ~TX_F_COLOR; TX_GPUSH(tx_gb, tx_gbn, tx_gbcap, c); }
}
#endif
TX_RT_API void tx_v_white(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_v_white(void *p) {
  tx_obj *c = (tx_obj *)p;
  if (c && (c->weak & TX_F_WHITE)) {
    c->weak = (c->weak & ~TX_F_WHITE) | TX_F_DYING;
    TX_GPUSH(tx_gs, tx_gsn, tx_gscap, c);
    TX_GPUSH(tx_gw, tx_gwn, tx_gwcap, c);
  }
}
#endif
TX_RT_API void tx_v_inc(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_v_inc(void *p) { if (p) ((tx_obj *)p)->rc++; }
#endif
static inline void tx_trace_node(tx_obj *n, void (*v)(void *)) { tx_trace = v; n->drop(n); tx_trace = NULL; }
TX_RT_API void tx_scan_black(tx_obj *n);
#if TX_RT_BODIES
TX_RT_DEF void tx_scan_black(tx_obj *n) {
  n->weak &= ~TX_F_COLOR;
  TX_GPUSH(tx_gb, tx_gbn, tx_gbcap, n);
  while (tx_gbn) { tx_obj *m = tx_gb[--tx_gbn]; tx_trace_node(m, tx_v_black); }
}
#endif
TX_RT_API void tx_collect(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_collect(void) {
  if (tx_collecting || tx_in_drop || tx_ncand == 0) return;
  tx_collecting = 1;
  TX_STAT(TXS_COLLECT);
  size_t n = tx_ncand;
  tx_obj **list = tx_cand;                       /* take the list; new candidates found while dropping go to a fresh one */
  tx_cand = NULL; tx_ncand = tx_capcand = 0;
  size_t nroots = 0;
  for (size_t i = 0; i < n; i++) {
    tx_obj *o = list[i];
    if (!o) continue;
    o->weak &= ~TX_F_BUF;
    if (o->weak & TX_F_DEAD) { o->weak &= ~TX_F_DEAD; if (o->weak == 0) tx_free_mem(o); }   /* dropped while waiting */
    else if (o->rc > 0) list[nroots++] = o;
  }
  tx_gc_seen = 0;
  for (size_t i = 0; i < nroots; i++) {          /* 1. mark gray: take away every reference that comes from inside the graph */
    tx_obj *r = list[i];
    if (r->weak & TX_F_GRAY) continue;
    r->weak |= TX_F_GRAY; TX_GPUSH(tx_gs, tx_gsn, tx_gscap, r); tx_gc_seen++;
    while (tx_gsn) { tx_obj *m = tx_gs[--tx_gsn]; tx_trace_node(m, tx_v_gray); }
  }
  for (size_t i = 0; i < nroots; i++) {          /* 2. scan: what still has a count is reachable from outside, so give its references back */
    TX_GPUSH(tx_gs, tx_gsn, tx_gscap, list[i]);
    while (tx_gsn) {
      tx_obj *m = tx_gs[--tx_gsn];
      if (!(m->weak & TX_F_GRAY)) continue;
      if (m->rc > 0) tx_scan_black(m);
      else { m->weak = (m->weak & ~TX_F_GRAY) | TX_F_WHITE; tx_trace_node(m, tx_v_scan); }
    }
  }
  tx_gwn = 0;
  for (size_t i = 0; i < nroots; i++) {          /* 3. what is white is garbage: list it */
    tx_obj *r = list[i];
    if (!(r->weak & TX_F_WHITE)) continue;
    r->weak = (r->weak & ~TX_F_WHITE) | TX_F_DYING;
    TX_GPUSH(tx_gs, tx_gsn, tx_gscap, r); TX_GPUSH(tx_gw, tx_gwn, tx_gwcap, r);
    while (tx_gsn) { tx_obj *m = tx_gs[--tx_gsn]; tx_trace_node(m, tx_v_white); }
  }
  free(list);
  /* 4. the garbage's references to each other and to the rest were taken away by step 1; give them back, so that the drops below can release
   * them like any other (a DYING object whose count reaches 0 is left alone, see tx_release_slow) */
  size_t nw = tx_gwn;
  for (size_t i = 0; i < nw; i++) tx_trace_node(tx_gw[i], tx_v_inc);
  for (size_t i = 0; i < nw; i++) { tx_obj *w = tx_gw[i]; w->drop(w); }
  for (size_t i = 0; i < nw; i++) {              /* 5. free the memory (a weak reference may still look at the husk) */
    tx_obj *w = tx_gw[i];
    w->rc = 0;
    w->weak &= ~(TX_F_DYING | TX_F_BUF | TX_F_DEAD);
    if (w->weak == 0) tx_free_mem(w);
  }
  tx_gwn = 0;
  TX_STAT_ADD(TXS_VISIT, (long)tx_gc_seen);
  /* the work of a collection is what it walked, so wait for a share of that many candidates; and when it found almost no garbage (a program whose
   * cycles are alive, like a compiler's syntax tree), wait twice as long as the last time (Nim's ORC does the same) */
  size_t base = tx_gc_seen / 2 > TX_GCLIMIT ? tx_gc_seen / 2 : TX_GCLIMIT;
  if (nw * 16 < nroots) { size_t d = tx_cand_limit * 2; tx_cand_limit = d > base ? d : base; if (tx_cand_limit > TX_GCMAX) tx_cand_limit = TX_GCMAX; }
  else tx_cand_limit = base;
  tx_collecting = 0;
}
#endif
TX_RT_API TX_NOINLINE void tx_gc_buffer(tx_obj *o);
#if TX_RT_BODIES
TX_RT_DEF TX_NOINLINE void tx_gc_buffer(tx_obj *o) {
  TX_STAT(TXS_CAND);
  o->weak |= TX_F_BUF;
  if (tx_ncand == tx_capcand) {
    tx_thread_register();
    tx_capcand = tx_capcand ? tx_capcand * 2 : 256;
    tx_cand = (tx_obj **)realloc(tx_cand, tx_capcand * sizeof(tx_obj *));
    if (!tx_cand) { fputs("texel: out of memory\n", stderr); exit(101); }
  }
  o->ci = (unsigned)tx_ncand;
  tx_cand[tx_ncand++] = o;
  if (tx_ncand >= tx_cand_limit) tx_collect();
}
#endif
/* the release of a value whose type can be part of a cycle */
static inline void tx_release_c_(void *p) {
  if (!p) return;
  TX_STAT(TXS_RELEASE);
  tx_obj *o = (tx_obj *)p;
  if (TX_UNLIKELY(--o->rc == 0)) tx_release_slow(p);
  else if (!(o->weak & (TX_F_BUF | TX_F_DYING))) tx_gc_buffer(o);     /* a DYING one is about to be freed by the collector */
}
/* texel's collect_cycles(): run a collection now; the number of objects freed */
/* C's errno, for std/fs: read it right after the call that failed (the interpreter keeps the value of its last C call for the same purpose) */
TX_UNUSED static inline int32_t tx_errno(void) { return (int32_t)errno; }
#ifdef _WIN32
/* the three Win32 calls std/fs needs that the C runtime does not have (windows.h cannot be read by libclang, so they are declared here by hand;
 * paths are UTF-16, as `const unsigned short *`): replace a file atomically, ask for a file's attributes (a link is a "reparse point"), and
 * the error Win32 left (its numbers are not errno's) */
__declspec(dllimport) int __stdcall MoveFileExW(const unsigned short *from, const unsigned short *to, unsigned long flags);
__declspec(dllimport) unsigned long __stdcall GetFileAttributesW(const unsigned short *path);
__declspec(dllimport) unsigned long __stdcall GetLastError(void);
TX_UNUSED static inline int32_t tx_win_replace(const void *from, const void *to) { return MoveFileExW((const unsigned short *)from, (const unsigned short *)to, 1u | 8u) ? 0 : (int32_t)GetLastError(); }
TX_UNUSED static inline int32_t tx_win_attrs(const void *path) { return (int32_t)GetFileAttributesW((const unsigned short *)path); }
TX_UNUSED static inline int32_t tx_win_error(void) { return (int32_t)GetLastError(); }
#endif
#if defined(_WIN32) && defined(TX_WIN_CONSOLE)
/* std/term: the console, in the mode where it sends and reads the same escape sequences as a Unix terminal (Windows 10 and later) */
#include <windows.h>
#include <io.h>
TX_RT_VAR(DWORD tx_con_in);
TX_RT_VAR(DWORD tx_con_out);
TX_RT_VAR(int tx_con_raw);
TX_UNUSED static inline int32_t tx_win_con_isatty(void) { return _isatty(0) && _isatty(1); }
TX_UNUSED static inline int32_t tx_win_isatty_fd(int32_t fd) { return _isatty(fd); }
TX_UNUSED static inline int32_t tx_win_con_width(void) {
  CONSOLE_SCREEN_BUFFER_INFO i;
  return GetConsoleScreenBufferInfo(GetStdHandle(STD_OUTPUT_HANDLE), &i) ? i.srWindow.Right - i.srWindow.Left + 1 : 80;
}
TX_RT_API void tx_win_con_restore(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_win_con_restore(void) {
  if (tx_con_raw) { SetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), tx_con_in); SetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), tx_con_out); tx_con_raw = 0; }
}
#endif
TX_UNUSED TX_RT_API int32_t tx_win_con_raw(int32_t on);
#if TX_RT_BODIES
TX_UNUSED TX_RT_DEF int32_t tx_win_con_raw(int32_t on) {
  static int hooked;
  if (!on) { tx_win_con_restore(); return 1; }
  if (tx_con_raw) return 1;
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE), out = GetStdHandle(STD_OUTPUT_HANDLE);
  if (!GetConsoleMode(in, &tx_con_in) || !GetConsoleMode(out, &tx_con_out)) return 0;
  /* 0x200: keys as escape sequences, no line buffering, echo or Ctrl-C handling; 0x1 | 0x4: output reads escape sequences */
  if (!SetConsoleMode(in, 0x200) || !SetConsoleMode(out, tx_con_out | 0x1 | 0x4)) return 0;
  tx_con_raw = 1;
  if (!hooked) { hooked = 1; atexit(tx_win_con_restore); }
  return 1;
}
#endif
/* up to n bytes, waiting at most ms (negative: for ever); 0 when none came */
TX_UNUSED static inline int32_t tx_win_con_read(void *buf, int32_t n, int32_t ms) {
  HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
  DWORD got = 0;
  if (WaitForSingleObject(in, ms < 0 ? INFINITE : (DWORD)ms) != 0) return 0;
  return ReadFile(in, buf, (DWORD)n, &got, NULL) ? (int32_t)got : 0;
}
#endif
TX_UNUSED static inline int32_t tx_clear_errno(void) { errno = 0; return 0; }      /* before a call that returns the same value for "end" and "error" (readdir) */
TX_UNUSED static inline int32_t tx_collect_now(void) {
  long before = (long)tx_live;
  tx_collect();
  return (int32_t)(before - (long)tx_live);
}
/* ---- hashing (std Map): splitmix64's finalizer for integers, SipHash-1-3 for strings, both keyed by a number picked once per process.
 * Without it, whoever supplies the keys (a request's JSON, say) can choose ones that all land in one place, and a map then takes the
 * square of their count. The number is one for all threads: a map copied to a thread keeps its slot table. */
#include <time.h>
#if defined(_WIN32)
__declspec(dllimport) int __cdecl rand_s(unsigned int *out);
#endif
#ifdef TX_THREADS
TX_RT_VAR(_Atomic uint64_t tx_seed_);
#else
TX_RT_VAR(uint64_t tx_seed_);
#endif
TX_RT_API TX_COLD uint64_t tx_seed_make(void);                   /* once: kept out of the maps' inner loops */
#if TX_RT_BODIES
TX_RT_DEF TX_COLD uint64_t tx_seed_make(void) {
  uint64_t seed = 0;
#if defined(_WIN32)
  unsigned int lo = 0, hi = 0;
  if (rand_s(&lo) == 0 && rand_s(&hi) == 0) seed = ((uint64_t)hi << 32) | lo;
#else
  FILE *f = fopen("/dev/urandom", "rb");
  if (f) {
    setvbuf(f, NULL, _IONBF, 0);
    if (fread(&seed, sizeof seed, 1, f) != 1) seed = 0;
    fclose(f);
  }
#endif
  /* a system with no source of random numbers: where the program and its stack were put, and the time, are still not known outside */
  if (!seed) seed = (uint64_t)(uintptr_t)&seed ^ ((uint64_t)(uintptr_t)&tx_seed_ << 20) ^ (uint64_t)time(NULL);
  seed |= 1;                                                    /* 0 means "not picked yet" */
#ifdef TX_THREADS
  uint64_t none = 0;
  if (!atomic_compare_exchange_strong(&tx_seed_, &none, seed)) seed = none;      /* another thread was first: its number */
#else
  tx_seed_ = seed;
#endif
  return seed;
}
#endif
/* A program that hashes picks the number before `main` (or when its library is loaded), and reading it is then a plain load: a test
 * and a possible call in the maps' loops kept C from reusing a key's hash, which cost a fifth of their speed. Other compilers, TinyCC
 * among them (the JIT runs no constructors), pick it at the first hash. */
#if defined(TX_USES_HASH) && (defined(__GNUC__) || defined(__clang__)) && !defined(__TINYC__)
static inline uint64_t tx_seed(void) {
#ifdef TX_THREADS
  return atomic_load_explicit(&tx_seed_, memory_order_relaxed);
#else
  return tx_seed_;
#endif
}
/* In every unit that reads it, not in the runtime's own: a split build's runtime object does not know that the program hashes. */
__attribute__((constructor)) static void tx_seed_at_start(void) { if (!tx_seed()) (void)tx_seed_make(); }
#else
static inline uint64_t tx_seed(void) {
#ifdef TX_THREADS
  uint64_t seed = atomic_load_explicit(&tx_seed_, memory_order_relaxed);
#else
  uint64_t seed = tx_seed_;
#endif
  if (TX_UNLIKELY(!seed)) seed = tx_seed_make();
  return seed;
}
#endif
static inline uint64_t tx_hash_u64(uint64_t x) {
  x ^= tx_seed();
  x ^= x >> 30; x *= 0xbf58476d1ce4e5b9ULL;
  x ^= x >> 27; x *= 0x94d049bb133111ebULL;
  return x ^ (x >> 31);
}
#define TX_SIPROUND                                                                              \
  do {                                                                                           \
    v0 += v1; v1 = (v1 << 13) | (v1 >> 51); v1 ^= v0; v0 = (v0 << 32) | (v0 >> 32);              \
    v2 += v3; v3 = (v3 << 16) | (v3 >> 48); v3 ^= v2;                                            \
    v0 += v3; v3 = (v3 << 21) | (v3 >> 43); v3 ^= v0;                                            \
    v2 += v1; v1 = (v1 << 17) | (v1 >> 47); v1 ^= v2; v2 = (v2 << 32) | (v2 >> 32);              \
  } while (0)
static inline uint64_t tx_siphash13(const void *data, size_t n, uint64_t k0, uint64_t k1) {
  const unsigned char *p = (const unsigned char *)data;
  uint64_t v0 = k0 ^ 0x736f6d6570736575ULL, v1 = k1 ^ 0x646f72616e646f6dULL;
  uint64_t v2 = k0 ^ 0x6c7967656e657261ULL, v3 = k1 ^ 0x7465646279746573ULL;
  uint64_t m;
  size_t i = 0;
  for (; i + 8 <= n; i += 8) {
    memcpy(&m, p + i, 8);                      /* in the machine's byte order: the values are not kept between runs anyway */
    v3 ^= m; TX_SIPROUND; v0 ^= m;
  }
  m = (uint64_t)n << 56;
  for (size_t j = 0; j < n - i; j++) m |= (uint64_t)p[i + j] << (8 * j);
  v3 ^= m; TX_SIPROUND; v0 ^= m;
  v2 ^= 0xff;
  TX_SIPROUND; TX_SIPROUND; TX_SIPROUND;
  return v0 ^ v1 ^ v2 ^ v3;
}
static inline uint64_t tx_hash_str(tx_str s) {
  uint64_t seed = tx_seed();
  return tx_siphash13(s.p, s.n, seed, seed * 0x9E3779B97F4A7C15ULL);
}
/* ---- arrays: the backend generates one struct and a few functions per element type
 * (see TX_ARRAY_DECL users in the generated code); these are the shared checks. */
#define TX_MOVED ((void *)(uintptr_t)1)     /* in place of the data of an array handed to another thread */
/* A failed array index says why: a moved array is left with length 0. Kept out of line, so a read is one test. */
static TX_COLD void tx_arr_bad(const void *data, const char *loc) {
  tx_panic(data == TX_MOVED ? "use of moved data" : "index out of bounds", loc);
}
static inline void tx_arr_check(int64_t i, size_t len, const char *loc) {
  TX_STAT(TXS_BOUNDS);
  if (TX_UNLIKELY(i < 0 || (uint64_t)i >= len)) tx_panic("index out of bounds", loc);
}
static inline ptrdiff_t tx_inl_at(ptrdiff_t i, ptrdiff_t n, const char *what, const char *loc) {
  TX_STAT(TXS_BOUNDS);
  if (TX_UNLIKELY(i < 0 || i >= n)) tx_panic(what, loc);
  return i;
}
static inline size_t tx_arr_grow(size_t cap, size_t elem, const char *loc) {
  size_t ncap = cap ? cap * 2 : 4;
  TX_STAT(TXS_GROW);
  if (ncap < cap || ncap > SIZE_MAX / elem) tx_panic("array too large", loc);
  TX_M_ALLOC(ncap * elem);
  return ncap;
}

/* ---- closures: a counted object whose second member is the function to call.
 * Each lambda gets its own environment struct (generated) that starts with this. */
typedef struct tx_clo { tx_obj tx_hdr; void (*fn)(void); } tx_clo;

#ifdef TX_THREADS
#ifndef _WIN32
#include <unistd.h>                 /* sysconf, for the number of cores */
#endif
/* `parallel for`: threads take the next `chunk` indexes until none are left. The caller is one of them. */
/* A pool thread has its own, still empty, copy of the program's top-level variables. A parallel loop may read them and may not write
 * them or count references, so each helper borrows the caller's values for the loop. The program supplies `tx_globals_lend`: with NULL
 * it gives the addresses of the calling thread's variables; with those of another thread it copies their values into its own. */
typedef const void *const *(*tx_lend_fn)(const void *const *from);
TX_RT_VARI(TX_TLS tx_lend_fn tx_globals_lend, NULL);
typedef struct { ptrdiff_t hi, chunk; _Atomic ptrdiff_t next; tx_clo *body; tx_lend_fn lend; const void *const *globals; } tx_par;
static void tx_par_work(void *p) {
  tx_par *j = (tx_par *)p;
  ptrdiff_t lo = atomic_load(&j->next), end;
  while (lo < j->hi) {
    end = (size_t)j->hi - (size_t)lo <= (size_t)j->chunk ? j->hi : lo + j->chunk;
    if (!atomic_compare_exchange_weak(&j->next, &lo, end)) continue;
    ((void (*)(tx_clo *, ptrdiff_t, ptrdiff_t))j->body->fn)(j->body, lo, end);
    lo = atomic_load(&j->next);
  }
}
static inline ptrdiff_t tx_cores(void);
/* `tx_cores` asks the system, which on Linux reads a file (about 6 us): once is enough. */
TX_RT_VAR(atomic_long tx_ncores);
static inline ptrdiff_t tx_cores_cached(void) {
  long n = atomic_load_explicit(&tx_ncores, memory_order_relaxed);
  if (!n) atomic_store(&tx_ncores, n = (long)tx_cores());
  return n;
}
static inline ptrdiff_t tx_cores(void) {
#ifdef _WIN32
  SYSTEM_INFO si; GetSystemInfo(&si); return (ptrdiff_t)si.dwNumberOfProcessors;
#elif defined(_SC_NPROCESSORS_ONLN)
  long n = sysconf(_SC_NPROCESSORS_ONLN); return n > 0 ? (ptrdiff_t)n : 1;
#else
  return 4;
#endif
}

/* The pool: workers are started when first needed and then sleep between loops. A loop offers `seats` of them a share; the caller
 * works too, and once it finds no index left it takes the offer back, so a worker that is slow to wake is not waited for. One loop
 * at a time uses the pool: a second one (nested, or from another thread) runs on its caller alone. */
#ifdef _WIN32
TX_RT_VARI(SRWLOCK tx_pool_m, SRWLOCK_INIT);
TX_RT_VARI(CONDITION_VARIABLE tx_pool_work, CONDITION_VARIABLE_INIT);
TX_RT_VARI(CONDITION_VARIABLE tx_pool_done, CONDITION_VARIABLE_INIT);
#  define TX_POOL_LOCK() AcquireSRWLockExclusive(&tx_pool_m)
#  define TX_POOL_UNLOCK() ReleaseSRWLockExclusive(&tx_pool_m)
#  define TX_POOL_WAIT(c) SleepConditionVariableSRW(&(c), &tx_pool_m, INFINITE, 0)
#  define TX_POOL_WAKE_ONE(c) WakeConditionVariable(&(c))
#else
TX_RT_VARI(pthread_mutex_t tx_pool_m, PTHREAD_MUTEX_INITIALIZER);
TX_RT_VARI(pthread_cond_t tx_pool_work, PTHREAD_COND_INITIALIZER);
TX_RT_VARI(pthread_cond_t tx_pool_done, PTHREAD_COND_INITIALIZER);
#  define TX_POOL_LOCK() pthread_mutex_lock(&tx_pool_m)
#  define TX_POOL_UNLOCK() pthread_mutex_unlock(&tx_pool_m)
#  define TX_POOL_WAIT(c) pthread_cond_wait(&(c), &tx_pool_m)
#  define TX_POOL_WAKE_ONE(c) pthread_cond_signal(&(c))
#endif
TX_RT_VAR(tx_par *tx_pool_job);                               /* the loop that is offering seats, or NULL */
TX_RT_VAR(ptrdiff_t tx_pool_seats);
TX_RT_VAR(ptrdiff_t tx_pool_active);                          /* workers inside the loop now */
TX_RT_VAR(ptrdiff_t tx_pool_size);
TX_RT_VAR(int tx_pool_busy);
TX_RT_VAR(atomic_size_t tx_pool_offers);                      /* bumped for each loop offered */
TX_RT_VAR(atomic_size_t tx_pool_running);                     /* `tx_pool_active`, readable without the lock */
/* A short active wait before sleeping: waking a sleeping thread costs far more than a tiny loop. None when a loop wants more
 * threads than there are cores, where spinning only takes a core from the thread being waited for. */
#define TX_SPIN 2000
#if defined(__x86_64__) || defined(__i386__)
#  define TX_RELAX() __builtin_ia32_pause()
#elif defined(__aarch64__) || defined(__arm__)
#  define TX_RELAX() __asm__ volatile("yield")
#else
#  define TX_RELAX() ((void)0)
#endif
static void tx_pool_worker(void *unused) {
  (void)unused;
  TX_POOL_LOCK();
  for (;;) {
    if ((!tx_pool_job || tx_pool_seats <= 0) && tx_pool_size < tx_cores_cached()) {
      size_t seen = atomic_load(&tx_pool_offers);
      TX_POOL_UNLOCK();
      for (int k = 0; k < TX_SPIN && atomic_load_explicit(&tx_pool_offers, memory_order_relaxed) == seen; k++) TX_RELAX();
      TX_POOL_LOCK();
    }
    while (!tx_pool_job || tx_pool_seats <= 0) TX_POOL_WAIT(tx_pool_work);
    tx_par *j = tx_pool_job;
    tx_pool_seats--; tx_pool_active++; atomic_fetch_add(&tx_pool_running, 1);
    TX_POOL_UNLOCK();
    if (j->lend) j->lend(j->globals);
    tx_par_work(j);
    TX_POOL_LOCK();
    atomic_fetch_sub(&tx_pool_running, 1);
    if (--tx_pool_active == 0) TX_POOL_WAKE_ONE(tx_pool_done);
  }
}
static void tx_pool_run(tx_par *j, ptrdiff_t helpers) {
  TX_POOL_LOCK();
  if (tx_pool_busy) { TX_POOL_UNLOCK(); tx_par_work(j); return; }
  tx_pool_busy = 1;
  while (tx_pool_size < helpers) {                            /* never joined: they end with the program */
    tx_thread_start(tx_pool_worker, NULL, "parallel for");
    tx_pool_size++;
  }
  tx_pool_job = j; tx_pool_seats = helpers;
  atomic_fetch_add(&tx_pool_offers, 1);
  for (ptrdiff_t k = 0; k < helpers; k++) TX_POOL_WAKE_ONE(tx_pool_work);
  TX_POOL_UNLOCK();
  tx_par_work(j);
  TX_POOL_LOCK();
  tx_pool_job = NULL; tx_pool_seats = 0;                      /* `j` is on this stack: nobody may join from here on */
  if (tx_pool_active > 0 && helpers < tx_cores_cached()) {
    TX_POOL_UNLOCK();
    for (int k = 0; k < TX_SPIN && atomic_load(&tx_pool_running) > 0; k++) TX_RELAX();
    TX_POOL_LOCK();
  }
  while (tx_pool_active > 0) TX_POOL_WAIT(tx_pool_done);
  tx_pool_busy = 0;
  TX_POOL_UNLOCK();
}
static inline void tx_parallel(ptrdiff_t lo, ptrdiff_t hi, ptrdiff_t threads, ptrdiff_t chunk, tx_clo *body) {
  if (threads < 0 || chunk < 0) tx_panic("`parallel` needs `threads` and `chunk` of 0 or more", "parallel for");
  if (lo >= hi) return;
  size_t n = (size_t)hi - (size_t)lo;
  if (!threads) threads = tx_cores_cached();
  if (threads > 256) threads = 256;
  if (!chunk) chunk = (ptrdiff_t)(n / ((size_t)threads * 8)) + 1;
  size_t pieces = (n - 1) / (size_t)chunk + 1;
  if ((size_t)threads > pieces) threads = (ptrdiff_t)pieces;
  tx_par j; j.hi = hi; j.chunk = chunk; j.body = body; atomic_init(&j.next, lo);
  j.lend = tx_globals_lend; j.globals = j.lend ? j.lend(NULL) : NULL;
  if (threads > 1) tx_pool_run(&j, threads - 1);
  else tx_par_work(&j);
}
#endif

/* ---- strings: counted buffers behind a tx_str ---- */
TX_RT_API void tx_drop_plain(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_drop_plain(void *p) { (void)p; }
#endif
static inline tx_str tx_retain_str(tx_str s) { tx_retain_(s.own); return s; }
/* A str holds no references and nothing weak can point at it: its buffer is freed at once, without the general drop path. */
static inline void tx_release_str(tx_str s) {
  tx_obj *o = s.own;
  if (!o) return;
  TX_STAT(TXS_RELEASE);
  if (--o->rc == 0) { if (TX_UNLIKELY(o->drop != tx_drop_plain)) tx_release_slow(o); else tx_free_mem(o); }
}
/* A string that is being extended lives in a buffer with room to spare, so that `s += x` in a loop is not quadratic. Strings
 * never change, so writing past the longest one in the buffer is seen by no other; it only takes their NUL byte, which `c_str`
 * gives back with a copy that lasts as long as the buffer. */
typedef struct tx_strcopy { struct tx_strcopy *next; } tx_strcopy;
typedef struct { tx_obj hdr; size_t used, cap; tx_strcopy *copies; } tx_strbuf;
TX_RT_API void tx_drop_strbuf(void *p);
#if TX_RT_BODIES
TX_RT_DEF void tx_drop_strbuf(void *p) {
  tx_strcopy *c = ((tx_strbuf *)p)->copies;
  while (c) { tx_strcopy *next = c->next; free(c); c = next; }
}
#endif
/* C reads text up to the first NUL byte, so a str holding one would silently lose its end. `s.ptr` is for the raw bytes. */
static inline char *tx_c_str(tx_str s, const char *loc) {
  if (s.n && TX_UNLIKELY(memchr(s.p, 0, s.n) != NULL)) tx_panic("c_str: the text holds a NUL byte, so C would see only part of it", loc);
  if (s.own && TX_UNLIKELY(s.p[s.n] != 0)) {                 /* only an extended buffer can lack it */
    tx_strbuf *b = (tx_strbuf *)s.own;
    tx_strcopy *c = (tx_strcopy *)malloc(sizeof *c + s.n + 1);
    if (!c) tx_panic("out of memory", loc);
    char *d = (char *)(c + 1);
    memcpy(d, s.p, s.n); d[s.n] = 0;
    c->next = b->copies; b->copies = c;
    return d;
  }
  return (char *)s.p;
}
static inline tx_str tx_str_new(const char *p, size_t n, const char *loc) {
  tx_obj *o = (tx_obj *)tx_new_raw(sizeof(tx_obj) + n + 1, tx_drop_plain, loc);
  TX_STAT(TXS_STR);
  char *d = (char *)(o + 1);
  if (n) memcpy(d, p, n);
  d[n] = 0;
  return (tx_str){ d, n, o };
}
/* std/str's searches and repeat: the C library does the scanning (memchr, memcmp, memcpy); a text may hold NUL bytes. */
static inline int64_t tx_str_find(const void *s, size_t n, const void *p, size_t m, int64_t from) {
  size_t i = from > 0 ? (size_t)from : 0;
  if (i > n || m > n - i) return -1;
  if (!m) return (int64_t)i;
  const char *h = (const char *)s, *q = (const char *)p, *end = h + (n - m) + 1;       /* one past the last place it fits */
  for (const char *c = h + i; c < end; c++) {
    c = (const char *)memchr(c, (unsigned char)q[0], (size_t)(end - c));
    if (!c) break;
    if (!memcmp(c + 1, q + 1, m - 1)) return (int64_t)(c - h);
  }
  return -1;
}
static inline int64_t tx_str_rfind(const void *s, size_t n, const void *p, size_t m) {
  if (m > n) return -1;
  if (!m) return (int64_t)n;
  const char *h = (const char *)s, *q = (const char *)p;
  for (size_t i = n - m + 1; i-- > 0;)
    if (h[i] == q[0] && !memcmp(h + i + 1, q + 1, m - 1)) return (int64_t)i;
  return -1;
}
static inline tx_str tx_str_case(const void *s, size_t n, int32_t upper) {
  tx_str r = tx_str_new((const char *)s, n, upper ? "str.to_upper" : "str.to_lower");
  unsigned char *d = (unsigned char *)r.p, lo = upper ? 'a' : 'A';
  for (size_t i = 0; i < n; i++) if ((unsigned char)(d[i] - lo) < 26) d[i] ^= 32;
  return r;
}
static inline tx_str tx_str_repeat(const void *s, size_t n, int64_t times) {
  if (times <= 0 || !n) return tx_str_new("", 0, "str.repeat");
  if ((uint64_t)times > (SIZE_MAX - sizeof(tx_obj) - 1) / n) tx_panic("out of memory", "str.repeat");
  size_t all = n * (size_t)times;
  tx_obj *o = (tx_obj *)tx_new_raw(sizeof(tx_obj) + all + 1, tx_drop_plain, "str.repeat");
  TX_STAT(TXS_STR);
  char *d = (char *)(o + 1);
  memcpy(d, s, n);
  for (size_t done = n; done < all;) {                                                 /* copy what is there, doubling */
    size_t k = done < all - done ? done : all - done;
    memcpy(d + done, d, k);
    done += k;
  }
  d[all] = 0;
  return (tx_str){ d, all, o };
}

/* Appending to an array[u8] and joining an array[str] in one go, for std. The layout is the one the C backend gives every array. */
typedef struct tx_bytes { tx_obj hdr; size_t len, cap; uint8_t *data; } tx_bytes;
typedef struct tx_strs { tx_obj hdr; size_t len, cap; tx_str *data; } tx_strs;
/* An array whose elements were handed to a thread (`move`) is left empty, with this in place of its data: reading an element
 * or adding one stops the program. */
/* `to`, a new empty array, takes what `from` holds. Every array has the same header, whatever its element type. */
/* std insert_at and remove_at: in the n elements at p, moves the last to the front (left == 0), or the first to the back. What an
 * element refers to moves with its bytes, so no counts change. */
static inline void tx_bytes_rotate(void *p, size_t n, size_t size, int32_t left) {
  unsigned char small[128], *d = (unsigned char *)p, *t = small;
  if (n < 2) return;
  if (size > sizeof small && !(t = (unsigned char *)malloc(size))) tx_panic("out of memory", "insert_at");
  size_t rest = (n - 1) * size;
  if (left) { memcpy(t, d, size); memmove(d, d + size, rest); memcpy(d + rest, t, size); }
  else      { memcpy(t, d + rest, size); memmove(d + size, d, rest); memcpy(d, t, size); }
  if (t != small) free(t);
}
static inline void tx_arr_take(void *from, void *to) {
  unsigned char *f = (unsigned char *)from + sizeof(tx_obj), *t = (unsigned char *)to + sizeof(tx_obj);
  void *mark = TX_MOVED, *data;
  size_t none[2] = { 0, 0 };
  memcpy(&data, f + sizeof none, sizeof data);
  if (data == mark) tx_panic("use of moved data", "move");
  memcpy(t, f, sizeof none + sizeof data);
  memcpy(f, none, sizeof none);
  memcpy(f + sizeof none, &mark, sizeof mark);
}
static inline void tx_bytes_add(void *to, const void *p, size_t n) {
  tx_bytes *b = (tx_bytes *)to;
  if (!n) return;
  if (n > b->cap - b->len) {
    if ((void *)b->data == TX_MOVED) tx_panic("use of moved data", "std");
    size_t cap = b->cap ? b->cap : 16;
    while (n > cap - b->len) { if (cap > SIZE_MAX / 2) tx_panic("array too large", "std"); cap *= 2; }
    uint8_t *d = (uint8_t *)realloc(b->data, cap);
    if (!d) tx_panic("out of memory", "std");
    TX_STAT(TXS_GROW);
    TX_M_ALLOC(cap);
    b->data = d; b->cap = cap;
  }
  memcpy(b->data + b->len, p, n);
  b->len += n;
}
static inline tx_str tx_str_join(const void *parts, const void *sep, size_t m) {
  const tx_strs *a = (const tx_strs *)parts;
  if (a->len == 1) return tx_retain_str(a->data[0]);                      /* nothing to join: strings never change */
  size_t all = a->len ? (a->len - 1) * m : 0;
  for (size_t i = 0; i < a->len; i++) all += a->data[i].n;
  if (!all) return tx_str_new("", 0, "join");
  tx_obj *o = (tx_obj *)tx_new_raw(sizeof(tx_obj) + all + 1, tx_drop_plain, "join");
  TX_STAT(TXS_STR);
  char *d = (char *)(o + 1), *at = d;
  for (size_t i = 0; i < a->len; i++) {
    if (i && m) { memcpy(at, sep, m); at += m; }
    if (a->data[i].n) { memcpy(at, a->data[i].p, a->data[i].n); at += a->data[i].n; }
  }
  d[all] = 0;
  return (tx_str){ d, all, o };
}

/* A code point as UTF-8 in `o` (at most 4 bytes); one that is not a character (a surrogate, past U+10FFFF) becomes U+FFFD. */
static inline size_t tx_utf8_enc(uint32_t c, unsigned char *o) {
  if (c > 0x10FFFFu || (c >= 0xD800u && c <= 0xDFFFu)) c = 0xFFFDu;
  if (c < 0x80u) { o[0] = (unsigned char)c; return 1; }
  if (c < 0x800u) { o[0] = (unsigned char)(0xC0u | (c >> 6)); o[1] = (unsigned char)(0x80u | (c & 0x3Fu)); return 2; }
  if (c < 0x10000u) {
    o[0] = (unsigned char)(0xE0u | (c >> 12)); o[1] = (unsigned char)(0x80u | ((c >> 6) & 0x3Fu)); o[2] = (unsigned char)(0x80u | (c & 0x3Fu));
    return 3;
  }
  o[0] = (unsigned char)(0xF0u | (c >> 18)); o[1] = (unsigned char)(0x80u | ((c >> 12) & 0x3Fu));
  o[2] = (unsigned char)(0x80u | ((c >> 6) & 0x3Fu)); o[3] = (unsigned char)(0x80u | (c & 0x3Fu));
  return 4;
}
/* `char` (bits 8) is one byte, written as it is; `rune` (bits 32) is written as UTF-8. */
static inline void tx_write_char(uint32_t c, int bits) {
  unsigned char b[4];
  size_t n = bits == 8 ? (b[0] = (unsigned char)c, (size_t)1) : tx_utf8_enc(c, b);
  tx_put((const char *)b, n);
}
static inline tx_str tx_char_str(uint32_t c, int bits, const char *loc) {
  unsigned char b[4];
  size_t n = bits == 8 ? (b[0] = (unsigned char)c, (size_t)1) : tx_utf8_enc(c, b);
  return tx_str_new((const char *)b, n, loc);
}
static inline void tx_sink_push(void) {
  if (tx_nsinks == tx_capsinks) {
    tx_thread_register();
    tx_capsinks = tx_capsinks ? tx_capsinks * 2 : 8;
    tx_sinks = (tx_buf *)realloc(tx_sinks, tx_capsinks * sizeof(tx_buf));
    if (!tx_sinks) { fputs("texel: out of memory\n", stderr); exit(101); }
    memset(tx_sinks + tx_nsinks, 0, (tx_capsinks - tx_nsinks) * sizeof(tx_buf));
  }
  tx_sinks[tx_nsinks++].n = 0;   /* the buffer of this depth is kept from last time */
}
static inline tx_str tx_sink_pop(const char *loc) {
  tx_buf *b = &tx_sinks[--tx_nsinks];
  tx_str s = tx_str_new(b->p, b->n, loc);
  if (b->cap > 65536) { free(b->p); b->p = NULL; b->cap = 0; }   /* one huge string does not stay reserved */
  return s;
}
static inline bool tx_str_eq(tx_str a, tx_str b) { return a.n == b.n && (a.n == 0 || memcmp(a.p, b.p, a.n) == 0); }
static inline tx_str tx_arg(int32_t i, const char *loc) {
  if (i < 0 || i >= tx_argc) tx_panic("argument number out of range", loc);
  return (tx_str){ tx_argv[i], strlen(tx_argv[i]), NULL };
}
static inline uint8_t tx_str_at(tx_str s, int64_t i, const char *loc) {
  TX_STAT(TXS_BOUNDS);
  if (TX_UNLIKELY(i < 0 || (uint64_t)i >= s.n)) tx_panic("index out of bounds", loc);
  return (uint8_t)s.p[i];
}
static inline tx_str tx_str_cat(tx_str a, tx_str b, const char *loc) {
  if (a.n > SIZE_MAX / 2 - 64 || b.n > SIZE_MAX / 2 - a.n) tx_panic("string too long", loc);
  size_t n = a.n + b.n;
  if (a.own && n >= 64) {                                     /* a string is growing: append in place, or give it room */
    tx_strbuf *s = a.own->drop == tx_drop_strbuf ? (tx_strbuf *)a.own : NULL;
    if (s && a.p + a.n == (char *)(s + 1) + s->used && b.n <= s->cap - s->used) {
      char *d = (char *)(s + 1) + s->used;
      if (b.n) memcpy(d, b.p, b.n);                          /* `b` may be part of this buffer: it ends before `d` */
      d[b.n] = 0;
      s->used += b.n;
      tx_retain_(a.own);
      return (tx_str){ a.p, n, a.own };
    }
    s = (tx_strbuf *)tx_new_obj(sizeof(tx_strbuf) + 2 * n + 1, tx_drop_strbuf, loc);
    s->used = n; s->cap = 2 * n; s->copies = NULL;
    TX_STAT(TXS_STR);
    char *d = (char *)(s + 1);
    if (a.n) memcpy(d, a.p, a.n);
    if (b.n) memcpy(d + a.n, b.p, b.n);
    d[n] = 0;
    return (tx_str){ d, n, &s->hdr };
  }
  tx_obj *o = (tx_obj *)tx_new_raw(sizeof(tx_obj) + n + 1, tx_drop_plain, loc);
  TX_STAT(TXS_STR);
  char *d = (char *)(o + 1);
  if (a.n) memcpy(d, a.p, a.n);
  if (b.n) memcpy(d + a.n, b.p, b.n);
  d[a.n + b.n] = 0;
  return (tx_str){ d, a.n + b.n, o };
}
static inline int32_t tx_str_cmp(tx_str a, tx_str b) {
  size_t n = a.n < b.n ? a.n : b.n;
  int c = n ? memcmp(a.p, b.p, n) : 0;
  if (c) return c < 0 ? -1 : 1;
  return a.n < b.n ? -1 : a.n > b.n;
}
static inline tx_str tx_str_slice(tx_str s, int64_t lo, int64_t hi, const char *loc) {
  if (lo < 0 || hi < lo || (uint64_t)hi > s.n) tx_panic("string slice out of bounds", loc);
  if ((uint64_t)(hi - lo) == s.n) return tx_retain_str(s);                  /* all of it: strings never change */
  if (hi == lo) return TX_STR("");
  return tx_str_new(s.p + lo, (size_t)(hi - lo), loc);
}
/* a slice range lo..hi against a length: panics with the three numbers, and gives hi back so it can sit inside a call */
static inline int64_t tx_range_ck(int64_t len, int64_t lo, int64_t hi, const char *loc) {
  if (lo < 0 || hi < lo || hi > len) {
    char msg[112];
    snprintf(msg, sizeof msg, "slice range %lld..%lld out of bounds (length %lld)", (long long)lo, (long long)hi, (long long)len);
    tx_panic(msg, loc);
  }
  return hi;
}
static inline void *tx_nn(void *p, const char *loc) {
  if (!p) tx_panic("null reference", loc);
  return p;
}
#ifdef TX_LEAKCHECK
TX_RT_API void tx_leakcheck(void);
#if TX_RT_BODIES
TX_RT_DEF void tx_leakcheck(void) {
  tx_collect();                          /* a cycle nobody can reach is not a leak the program could have avoided */
  if (tx_live != 0 && !tx_panicking) {
    fflush(stdout);
    fprintf(stderr, "texel: leak: %ld object(s) never released\n", (long)tx_live);
    /* the allocation sites that still hold objects, most first (the table's own entries are not objects) */
    const char *site[512]; long cnt[512]; int ns = 0;
    for (int i = 0; i < 4096; i++)
      for (tx_lk *e = tx_lk_tab[i]; e; e = e->next) {
        int k = 0;
        while (k < ns && strcmp(site[k], e->loc) != 0) k++;
        if (k == ns && ns < 512) { site[ns] = e->loc; cnt[ns++] = 0; }
        if (k < ns) cnt[k]++;
      }
    for (int shown = 0; shown < 8 && ns > 0; shown++) {
      int b = 0;
      for (int k = 1; k < ns; k++) if (cnt[k] > cnt[b]) b = k;
      fprintf(stderr, "  %ld allocated at %s\n", cnt[b], site[b]);
      site[b] = site[ns - 1]; cnt[b] = cnt[ns - 1]; ns--;
    }
    _Exit(102);
  }
}
#endif
#endif

/* ---- Sockets (std/net). Every socket is non-blocking: -1 from accept, recv and send means "not now, wait with tx_net_poll". An error
 * is -2, and tx_net_why gives its text. A socket is an int64_t for texel. */
#ifdef TX_NET
#ifndef TX_TLS_NET
#  define TX_TLS_NET TX_TLS
#endif
TX_RT_VAR(TX_TLS_NET char tx_net_msg[256]);
#if defined(__EMSCRIPTEN__)
static inline int64_t tx_net_none(void) { snprintf(tx_net_msg, sizeof tx_net_msg, "sockets are not available in WebAssembly"); return -2; }
static inline int64_t tx_net_dial(const void *h, int32_t p, int32_t n) { (void)h; (void)p; if (n > 0) return -1; return tx_net_none(); }
static inline int64_t tx_net_listen(const void *h, int32_t p) { (void)h; (void)p; return tx_net_none(); }
static inline int64_t tx_net_accept(int64_t f) { (void)f; return tx_net_none(); }
static inline int64_t tx_net_recv(int64_t f, void *p, int64_t n) { (void)f; (void)p; (void)n; return tx_net_none(); }
static inline int64_t tx_net_send(int64_t f, const void *p, int64_t a, int64_t n) { (void)f; (void)p; (void)a; (void)n; return tx_net_none(); }
static inline int32_t tx_net_connected(int64_t f) { (void)f; return (int32_t)tx_net_none(); }
static inline void tx_net_close(int64_t f) { (void)f; }
static inline int32_t tx_net_port(int64_t f) { (void)f; return 0; }
static inline int32_t tx_net_poll(const void *f, const void *w, void *r, int32_t n, int32_t ms) { (void)f; (void)w; (void)r; (void)n; (void)ms; return 0; }
static inline int64_t tx_net_spawn(const void *a, int32_t n, int32_t e, void *f) { (void)a; (void)n; (void)e; (void)f; snprintf(tx_net_msg, sizeof tx_net_msg, "there are no processes in WebAssembly"); return -2; }
static inline int64_t tx_net_read(int64_t f, void *p, int64_t n) { (void)f; (void)p; (void)n; return tx_net_none(); }
static inline int64_t tx_net_write(int64_t f, const void *p, int64_t a, int64_t n) { (void)f; (void)p; (void)a; (void)n; return tx_net_none(); }
static inline void tx_net_pclose(int64_t f) { (void)f; }
static inline void tx_net_kill(int64_t p, int32_t force) { (void)p; (void)force; }
static inline int64_t tx_net_exit(int64_t p, int32_t block) { (void)p; (void)block; return tx_net_none(); }
#else
#ifdef _WIN32
typedef SOCKET tx_sock;
#  define TX_NET_BAD(s) ((s) == INVALID_SOCKET)
#  define tx_net_last() WSAGetLastError()
#  define TX_NET_AGAIN(e) ((e) == WSAEWOULDBLOCK || (e) == WSAEINPROGRESS || (e) == WSAEINTR || (e) == WSAECONNRESET + 100000)
#  define tx_net_shut(s) closesocket(s)
static inline void tx_net_start(void) { static int up; WSADATA d; if (!up) up = WSAStartup(MAKEWORD(2, 2), &d) == 0; }
static inline void tx_net_error(int e) {
  if (!FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL, (DWORD)e, 0, tx_net_msg, sizeof tx_net_msg, NULL))
    snprintf(tx_net_msg, sizeof tx_net_msg, "winsock error %d", e);
  tx_net_msg[strcspn(tx_net_msg, "\r\n")] = 0;
}
static inline void tx_net_nonblock(tx_sock s) { u_long on = 1; ioctlsocket(s, FIONBIO, &on); }
#else
#  include <fcntl.h>
#  include <netdb.h>
#  include <netinet/in.h>
#  include <poll.h>
#  include <signal.h>
#  include <spawn.h>
#  include <sys/socket.h>
#  include <sys/wait.h>
#  include <unistd.h>
extern char **environ;
typedef int tx_sock;
#  define TX_NET_BAD(s) ((s) < 0)
#  define tx_net_last() errno
#  define TX_NET_AGAIN(e) ((e) == EAGAIN || (e) == EWOULDBLOCK || (e) == EINPROGRESS || (e) == EINTR || (e) == ECONNABORTED)
#  define tx_net_shut(s) close(s)
static inline void tx_net_start(void) {}
static inline void tx_net_error(int e) { snprintf(tx_net_msg, sizeof tx_net_msg, "%s", strerror(e)); }
static inline void tx_net_nonblock(tx_sock s) { fcntl(s, F_SETFL, fcntl(s, F_GETFL, 0) | O_NONBLOCK); fcntl(s, F_SETFD, FD_CLOEXEC); }
#endif
static inline void tx_net_ready_socket(tx_sock s) {
  tx_net_nonblock(s);
#ifdef SO_NOSIGPIPE
  int on = 1;
  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);       /* writing to a closed connection is an error, not a signal */
#endif
}
static inline struct addrinfo *tx_net_resolve(const void *host, int32_t port, int passive) {
  struct addrinfo hints, *res = NULL;
  char service[16];
  const char *h = (const char *)host;
  tx_net_start();
  memset(&hints, 0, sizeof hints);
  hints.ai_family = passive && !*h ? AF_INET : AF_UNSPEC;         /* shortcut: listening on every interface is IPv4 only */
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = passive ? AI_PASSIVE : 0;
  snprintf(service, sizeof service, "%d", (int)port);
  int e = getaddrinfo(*h ? h : NULL, service, &hints, &res);      /* shortcut: looking a name up blocks every task */
  if (e) { snprintf(tx_net_msg, sizeof tx_net_msg, "%s", gai_strerror(e)); return NULL; }
  return res;
}
/* Starts connecting to the nth address of `host`: the socket, -1 if there is no nth address, -2 if that one failed at once. */
static inline int64_t tx_net_dial(const void *host, int32_t port, int32_t nth) {
  struct addrinfo *res = tx_net_resolve(host, port, 0), *a = res;
  while (a && nth > 0) { a = a->ai_next; nth--; }
  if (!a) { if (res) freeaddrinfo(res); return -1; }
  int64_t r = -2;
  tx_sock s = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
  if (TX_NET_BAD(s)) tx_net_error(tx_net_last());
  else {
    tx_net_ready_socket(s);
    if (connect(s, a->ai_addr, (int)a->ai_addrlen) == 0 || TX_NET_AGAIN(tx_net_last())) r = (int64_t)s;
    else { tx_net_error(tx_net_last()); tx_net_shut(s); }
  }
  freeaddrinfo(res);
  return r;
}
static inline int64_t tx_net_listen(const void *host, int32_t port) {
  struct addrinfo *res = tx_net_resolve(host, port, 1);
  if (!res) return -2;
  int64_t r = -2;
  for (struct addrinfo *a = res; a && r < 0; a = a->ai_next) {
    tx_sock s = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
    if (TX_NET_BAD(s)) { tx_net_error(tx_net_last()); continue; }
#ifndef _WIN32
    int on = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);      /* a restarted server gets its port back at once */
#endif
    if (bind(s, a->ai_addr, (int)a->ai_addrlen) == 0 && listen(s, 128) == 0) { tx_net_ready_socket(s); r = (int64_t)s; }
    else { tx_net_error(tx_net_last()); tx_net_shut(s); }
  }
  freeaddrinfo(res);
  return r;
}
static inline int64_t tx_net_accept(int64_t fd) {
  tx_sock s = accept((tx_sock)fd, NULL, NULL);
  if (!TX_NET_BAD(s)) { tx_net_ready_socket(s); return (int64_t)s; }
  int e = tx_net_last();
  if (TX_NET_AGAIN(e)) return -1;
  tx_net_error(e);
  return -2;
}
static inline int64_t tx_net_recv(int64_t fd, void *p, int64_t n) {
  int64_t r = (int64_t)recv((tx_sock)fd, (char *)p, (int)(n > 1 << 30 ? 1 << 30 : n), 0);
  if (r >= 0) return r;
  int e = tx_net_last();
  if (TX_NET_AGAIN(e)) return -1;
  tx_net_error(e);
  return -2;
}
static inline int64_t tx_net_send(int64_t fd, const void *p, int64_t from, int64_t n) {
#ifdef MSG_NOSIGNAL
  int flags = MSG_NOSIGNAL;
#else
  int flags = 0;
#endif
  int64_t left = n - from;
  int64_t r = (int64_t)send((tx_sock)fd, (const char *)p + from, (int)(left > 1 << 30 ? 1 << 30 : left), flags);
  if (r >= 0) return r;
  int e = tx_net_last();
  if (TX_NET_AGAIN(e)) return -1;
  tx_net_error(e);
  return -2;
}
static inline int32_t tx_net_connected(int64_t fd) {
  int e = 0;
  socklen_t len = sizeof e;
  if (getsockopt((tx_sock)fd, SOL_SOCKET, SO_ERROR, (char *)&e, &len) != 0) e = tx_net_last();
  if (e) tx_net_error(e);
  return (int32_t)e;
}
static inline void tx_net_close(int64_t fd) { tx_net_shut((tx_sock)fd); }
static inline int32_t tx_net_port(int64_t fd) {
  struct sockaddr_storage a;
  socklen_t len = sizeof a;
  if (getsockname((tx_sock)fd, (struct sockaddr *)&a, &len) != 0) return 0;
  return (int32_t)ntohs(a.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&a)->sin6_port : ((struct sockaddr_in *)&a)->sin_port);
}
#ifdef _WIN32
/* Windows cannot wait for a pipe and a socket in one call, so with a pipe among them it looks every 10 ms. A pipe being written is
 * taken to be worth another try after one such pause. */
static inline int32_t tx_net_poll_pipes(const int64_t *fds, const uint8_t *kind, uint8_t *ready, int32_t n, int32_t ms) {
  for (int32_t waited = 0;; waited += 10) {
    int32_t found = 0;
    for (int32_t i = 0; i < n; i++) {
      ready[i] = 0;
      if (kind[i] == 2) {
        DWORD there = 0;
        ready[i] = !PeekNamedPipe((HANDLE)(intptr_t)fds[i], NULL, 0, NULL, &there, NULL) || there > 0;
      } else if (kind[i] == 3) {
        ready[i] = waited > 0 || ms == 0;
      } else {
        WSAPOLLFD p;
        p.fd = (SOCKET)fds[i];
        p.events = kind[i] & 1 ? POLLOUT : POLLIN;
        p.revents = 0;
        ready[i] = WSAPoll(&p, 1, 0) > 0 && p.revents != 0;
      }
      found += ready[i];
    }
    if (found || (ms >= 0 && waited >= ms)) return found;
    Sleep(10);
  }
}
#endif
/* Waits up to `ms` (-1: for ever) until one of the sockets or pipes can be read, or written where its kind is odd; marks those. */
static inline int32_t tx_net_poll(const void *fds, const void *writing, void *ready, int32_t n, int32_t ms) {
#ifdef _WIN32
  for (int32_t i = 0; i < n; i++)
    if (((const uint8_t *)writing)[i] >= 2) {
      if (ms != 0) fflush(stdout);
      return tx_net_poll_pipes((const int64_t *)fds, (const uint8_t *)writing, (uint8_t *)ready, n, ms);
    }
#endif
  if (n <= 0) return 0;
#ifdef _WIN32
  WSAPOLLFD *p = (WSAPOLLFD *)malloc((size_t)n * sizeof *p);
#else
  struct pollfd *p = (struct pollfd *)malloc((size_t)n * sizeof *p);
#endif
  if (!p) return 0;
  for (int32_t i = 0; i < n; i++) {
    p[i].fd = (tx_sock)((const int64_t *)fds)[i];
    p[i].events = ((const uint8_t *)writing)[i] & 1 ? POLLOUT : POLLIN;
    p[i].revents = 0;
  }
  if (ms != 0) fflush(stdout);
#ifdef _WIN32
  int r = WSAPoll(p, (ULONG)n, ms);
#else
  int r = poll(p, (nfds_t)n, ms);
#endif
  for (int32_t i = 0; i < n; i++) ((uint8_t *)ready)[i] = r > 0 && p[i].revents != 0;
  free(p);
  return r > 0 ? r : 0;
}

/* ---- Child processes (std/process). The arguments are `argc` strings, each ended by a 0, so no shell ever reads them. tx_net_spawn
 * gives a handle (POSIX: the process id), or -2; `fds` gets the ends of the child's input, output and error pipes (-1: not captured).
 * Reading and writing them: -1 means "not now". tx_net_exit: the exit code (a signal is 128 + its number), -1 while it runs. */
#ifndef _WIN32
static inline int64_t tx_net_spawn(const void *args, int32_t argc, int32_t want_err, void *fds) {
  int p[3][2] = {{-1, -1}, {-1, -1}, {-1, -1}};
  char **argv = (char **)malloc(((size_t)argc + 1) * sizeof *argv);
  const char *a = (const char *)args;
  int e = 0;
  pid_t pid = -1;
  if (!argv) return -2;
  for (int32_t i = 0; i < argc; i++) { argv[i] = (char *)a; a += strlen(a) + 1; }
  argv[argc] = NULL;
  for (int i = 0; i < (want_err ? 3 : 2) && !e; i++) {
    if (pipe(p[i]) != 0) e = errno;
    else { fcntl(p[i][0], F_SETFD, FD_CLOEXEC); fcntl(p[i][1], F_SETFD, FD_CLOEXEC); }
  }
  if (!e) {
    posix_spawn_file_actions_t act;
    posix_spawnattr_t attr;
    sigset_t def;
    posix_spawn_file_actions_init(&act);
    posix_spawnattr_init(&attr);
    sigemptyset(&def);
    sigaddset(&def, SIGPIPE);
    posix_spawnattr_setsigdefault(&attr, &def);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);
    posix_spawn_file_actions_adddup2(&act, p[0][0], 0);
    posix_spawn_file_actions_adddup2(&act, p[1][1], 1);
    if (want_err) posix_spawn_file_actions_adddup2(&act, p[2][1], 2);
    fflush(NULL);                                  /* what we printed comes before what the child prints */
    e = posix_spawnp(&pid, argv[0], &act, &attr, argv, environ);
    posix_spawn_file_actions_destroy(&act);
    posix_spawnattr_destroy(&attr);
  }
  free(argv);
  int ours[3] = {p[0][1], p[1][0], p[2][0]}, theirs[3] = {p[0][0], p[1][1], p[2][1]};
  for (int i = 0; i < 3; i++) {
    if (theirs[i] >= 0) close(theirs[i]);
    if (ours[i] >= 0 && e) close(ours[i]);
    else if (ours[i] >= 0) fcntl(ours[i], F_SETFL, fcntl(ours[i], F_GETFL, 0) | O_NONBLOCK);
    ((int64_t *)fds)[i] = e ? -1 : ours[i];
  }
  if (e) { tx_net_error(e); return -2; }
  return (int64_t)pid;
}
static inline int64_t tx_net_read(int64_t fd, void *p, int64_t n) {
  int64_t r = (int64_t)read((int)fd, p, (size_t)n);
  if (r >= 0) return r;
  if (TX_NET_AGAIN(errno)) return -1;
  tx_net_error(errno);
  return -2;
}
static inline int64_t tx_net_write(int64_t fd, const void *p, int64_t from, int64_t n) {
  struct sigaction ignore, old;                   /* a child that stopped reading is an error here, not the end of this program */
  memset(&ignore, 0, sizeof ignore);
  ignore.sa_handler = SIG_IGN;
  sigaction(SIGPIPE, &ignore, &old);
  int64_t r = (int64_t)write((int)fd, (const char *)p + from, (size_t)(n - from));
  int e = errno;
  sigaction(SIGPIPE, &old, NULL);
  if (r >= 0) return r;
  if (TX_NET_AGAIN(e)) return -1;
  tx_net_error(e);
  return -2;
}
static inline void tx_net_pclose(int64_t fd) { close((int)fd); }
static inline void tx_net_kill(int64_t pid, int32_t force) { kill((pid_t)pid, force ? SIGKILL : SIGTERM); }
static inline int64_t tx_net_exit(int64_t pid, int32_t block) {
  int status = 0;
  pid_t r;
  do r = waitpid((pid_t)pid, &status, block ? 0 : WNOHANG); while (r < 0 && errno == EINTR);
  if (r == 0) return -1;
  if (r < 0) { tx_net_error(errno); return -2; }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
#else
/* One argument, quoted as the C library of the started program will read it back. */
static inline size_t tx_net_quote(char *out, const char *a) {
  size_t n = 0, slashes = 0;
  if (*a && !strpbrk(a, " \t\n\v\"")) {          /* cmd.exe and others read quotes their own way: none unless needed */
    n = strlen(a);
    memcpy(out, a, n);
    return n;
  }
  out[n++] = '"';
  for (; *a; a++) {
    if (*a == '\\') slashes++;
    else {
      if (*a == '"') for (size_t i = 0; i <= slashes; i++) out[n++] = '\\';
      slashes = 0;
    }
    out[n++] = *a;
  }
  for (size_t i = 0; i < slashes; i++) out[n++] = '\\';
  out[n++] = '"';
  return n;
}
static inline int64_t tx_net_spawn(const void *args, int32_t argc, int32_t want_err, void *fds) {
  const char *a = (const char *)args;
  size_t total = 0, len = 0, first = strlen(a);
  for (int32_t i = 0; i < argc; i++) { size_t k = strlen(a + total); total += k + 1; }
  if (first > 4 && (_stricmp(a + first - 4, ".bat") == 0 || _stricmp(a + first - 4, ".cmd") == 0)) {
    snprintf(tx_net_msg, sizeof tx_net_msg, "batch files are not started: cmd.exe would read the arguments as commands");
    return -2;
  }
  char *line = (char *)malloc(2 * total + 3 * (size_t)argc + 1);
  if (!line) return -2;
  for (int32_t i = 0; i < argc; i++) {
    if (i) line[len++] = ' ';
    len += tx_net_quote(line + len, a);
    a += strlen(a) + 1;
  }
  line[len] = 0;
  int wn = MultiByteToWideChar(CP_UTF8, 0, line, -1, NULL, 0);
  WCHAR *wide = (WCHAR *)malloc((size_t)wn * sizeof *wide);
  if (!wide) { free(line); return -2; }
  MultiByteToWideChar(CP_UTF8, 0, line, -1, wide, wn);
  free(line);
  SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
  HANDLE p[3][2] = {{NULL, NULL}, {NULL, NULL}, {NULL, NULL}};
  int ok = 1;
  for (int i = 0; i < (want_err ? 3 : 2) && ok; i++) ok = CreatePipe(&p[i][0], &p[i][1], &sa, 0);
  HANDLE ours[3] = {p[0][1], p[1][0], p[2][0]}, theirs[3] = {p[0][0], p[1][1], p[2][1]};
  PROCESS_INFORMATION pi;
  if (ok) {
    STARTUPINFOW si;
    memset(&si, 0, sizeof si);
    si.cb = sizeof si;
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = p[0][0];
    si.hStdOutput = p[1][1];
    si.hStdError = want_err ? p[2][1] : GetStdHandle(STD_ERROR_HANDLE);
    for (int i = 0; i < 3; i++) if (ours[i]) SetHandleInformation(ours[i], HANDLE_FLAG_INHERIT, 0);
    DWORD nowait = PIPE_NOWAIT;
    SetNamedPipeHandleState(ours[0], &nowait, NULL, NULL);
    fflush(NULL);
    ok = CreateProcessW(NULL, wide, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
  }
  DWORD why = ok ? 0 : GetLastError();
  free(wide);
  for (int i = 0; i < 3; i++) {
    if (theirs[i]) CloseHandle(theirs[i]);
    if (ours[i] && !ok) CloseHandle(ours[i]);
    ((int64_t *)fds)[i] = ok && ours[i] ? (int64_t)(intptr_t)ours[i] : -1;
  }
  if (!ok) { tx_net_error((int)why); return -2; }
  CloseHandle(pi.hThread);
  return (int64_t)(intptr_t)pi.hProcess;
}
static inline int64_t tx_net_read(int64_t fd, void *p, int64_t n) {
  HANDLE h = (HANDLE)(intptr_t)fd;
  DWORD there = 0, got = 0;
  if (!PeekNamedPipe(h, NULL, 0, NULL, &there, NULL) || (there && !ReadFile(h, p, there < n ? there : (DWORD)n, &got, NULL))) {
    DWORD e = GetLastError();
    if (e == ERROR_BROKEN_PIPE) return 0;
    tx_net_error((int)e);
    return -2;
  }
  return there ? (int64_t)got : -1;
}
static inline int64_t tx_net_write(int64_t fd, const void *p, int64_t from, int64_t n) {
  DWORD wrote = 0;
  int64_t left = n - from;
  if (!WriteFile((HANDLE)(intptr_t)fd, (const char *)p + from, (DWORD)(left > 4096 ? 4096 : left), &wrote, NULL)) {
    tx_net_error((int)GetLastError());
    return -2;
  }
  return wrote || !left ? (int64_t)wrote : -1;
}
static inline void tx_net_pclose(int64_t fd) { CloseHandle((HANDLE)(intptr_t)fd); }
static inline void tx_net_kill(int64_t proc, int32_t force) { (void)force; TerminateProcess((HANDLE)(intptr_t)proc, 1); }
static inline int64_t tx_net_exit(int64_t proc, int32_t block) {
  HANDLE h = (HANDLE)(intptr_t)proc;
  DWORD code = 0;
  if (WaitForSingleObject(h, block ? INFINITE : 0) == WAIT_TIMEOUT) return -1;
  int ok = GetExitCodeProcess(h, &code);
  if (!ok) tx_net_error((int)GetLastError());
  CloseHandle(h);
  return ok ? (int64_t)code : -2;
}
#endif
#endif
static inline int32_t tx_net_why(void *buf, int32_t cap) {
  int32_t n = (int32_t)strlen(tx_net_msg);
  if (n > cap) n = cap;
  memcpy(buf, tx_net_msg, (size_t)n);
  return n;
}
#endif
#if defined(TX_NET) && defined(TX_MEASURE)
static inline int64_t tx_net_recv_measured(int64_t f, void *p, int64_t n) {
  int64_t got = tx_net_recv(f, p, n);
  if (got > 0) tx_m_received += (uint64_t)got;
  return got;
}
static inline int64_t tx_net_send_measured(int64_t f, const void *p, int64_t at, int64_t n) {
  int64_t put = tx_net_send(f, p, at, n);
  if (put > 0) tx_m_sent += (uint64_t)put;
  return put;
}
#define tx_net_recv(f, p, n) tx_net_recv_measured(f, p, n)
#define tx_net_send(f, p, at, n) tx_net_send_measured(f, p, at, n)
#endif

#endif
