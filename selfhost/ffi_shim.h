/* libffi and the dynamic loader, wrapped so texel code sees only pointers and ints (the interpreter in selfhost/vm.texel imports this as `ff`).
   Mirrors compiler/ffi.nim. A callback written in texel has the plain signature `void (*)(void *ret, void **args, void *user)`. */
#include <ffi.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <setjmp.h>
/* tx_catch below closes the interpolation buffers that rt.h keeps. rt.h is found when the generated C is compiled (it has an include guard); the
   header-import parse (libclang) has no -I for it and needs only the declarations, so there the cleanup is left out */
#if defined(__has_include)
#if __has_include("rt.h")
#include "rt.h"
#define TX_HAVE_RT 1
#endif
#endif

typedef void (*tx_cb)(void *ret, void **args, void *user);

static inline ffi_type *tx_ffi_t_void(void) { return &ffi_type_void; }
static inline ffi_type *tx_ffi_t_u8(void) { return &ffi_type_uint8; }
static inline ffi_type *tx_ffi_t_s8(void) { return &ffi_type_sint8; }
static inline ffi_type *tx_ffi_t_u16(void) { return &ffi_type_uint16; }
static inline ffi_type *tx_ffi_t_s16(void) { return &ffi_type_sint16; }
static inline ffi_type *tx_ffi_t_u32(void) { return &ffi_type_uint32; }
static inline ffi_type *tx_ffi_t_s32(void) { return &ffi_type_sint32; }
static inline ffi_type *tx_ffi_t_u64(void) { return &ffi_type_uint64; }
static inline ffi_type *tx_ffi_t_s64(void) { return &ffi_type_sint64; }
static inline ffi_type *tx_ffi_t_float(void) { return &ffi_type_float; }
static inline ffi_type *tx_ffi_t_double(void) { return &ffi_type_double; }
static inline ffi_type *tx_ffi_t_pointer(void) { return &ffi_type_pointer; }

/* a struct type made of `n` members; lives as long as the process */
static inline ffi_type *tx_ffi_t_struct(int n, ffi_type **members) {
  ffi_type *t = (ffi_type *)calloc(1, sizeof *t);
  ffi_type **els = (ffi_type **)calloc((size_t)n + 1, sizeof *els);
  for (int i = 0; i < n; i++) els[i] = members[i];
  t->type = FFI_TYPE_STRUCT;
  t->elements = els;
  return t;
}

/* errno as the last C function the interpreter called left it (the interpreter's own work in between could change the real one) */
static int tx_ffi_saved_errno;
static inline int tx_ffi_last_errno(void) { return tx_ffi_saved_errno; }

/* call `fn`; `nfixed` < 0: not variadic. 0 if libffi rejects the signature */
static inline int tx_ffi_call(void *fn, ffi_type *ret, int n, ffi_type **types, void **args, int nfixed, void *retbuf) {
  ffi_cif cif;
  ffi_status st = nfixed >= 0 ? ffi_prep_cif_var(&cif, FFI_DEFAULT_ABI, (unsigned)nfixed, (unsigned)n, ret, types)
                              : ffi_prep_cif(&cif, FFI_DEFAULT_ABI, (unsigned)n, ret, types);
  if (st != FFI_OK) return 0;
  void (*f)(void);
  memcpy(&f, &fn, sizeof f);                    /* ISO C has no cast from an object pointer to a function pointer */
  errno = 0;                                    /* so that what is left is this call's own */
  ffi_call(&cif, f, retbuf, args);
  tx_ffi_saved_errno = errno;
  return 1;
}

/* The interpreter is not thread-safe: a callback that C runs on a thread it started would corrupt it, so it stops with a message. */
#if defined(_WIN32)
#include <windows.h>
static unsigned long tx_thread_id(void) { return GetCurrentThreadId(); }
#else
#include <pthread.h>
static uintptr_t tx_thread_id(void) { return (uintptr_t)pthread_self(); }
#endif
typedef struct { tx_cb cb; void *user; uintptr_t owner; } tx_cbrec;
static void tx_closure_tramp(ffi_cif *cif, void *ret, void **args, void *user) {
  tx_cbrec *r = (tx_cbrec *)user;
  (void)cif;
  if ((uintptr_t)tx_thread_id() != r->owner) {
    fputs("texel: C called a texel function on another thread, which the interpreter cannot run: build the program instead\n", stderr);
    _Exit(101);
  }
  r->cb(ret, args, r->user);
}

/* a C function pointer that runs `cb(ret, args, user)`; NULL if libffi refuses */
static inline void *tx_ffi_callback(ffi_type *ret, int n, ffi_type **types, tx_cb cb, void *user) {
  ffi_cif *cif = (ffi_cif *)calloc(1, sizeof *cif);          /* lives as long as the process */
  ffi_type **ts = (ffi_type **)calloc((size_t)n + 1, sizeof *ts);
  for (int i = 0; i < n; i++) ts[i] = types[i];
  if (ffi_prep_cif(cif, FFI_DEFAULT_ABI, (unsigned)n, ret, ts) != FFI_OK) return NULL;
  void *code = NULL;
  ffi_closure *clo = (ffi_closure *)ffi_closure_alloc(sizeof(ffi_closure) + 64, &code);
  if (!clo) return NULL;
  tx_cbrec *r = (tx_cbrec *)malloc(sizeof *r);
  r->cb = cb;
  r->user = user;
  r->owner = (uintptr_t)tx_thread_id();
  if (ffi_prep_closure_loc(clo, cif, tx_closure_tramp, r, code) != FFI_OK) return NULL;
  return code;
}

/* aborts that a REPL survives: `tx_catch` runs `body`; a `tx_throw` anywhere below it unwinds back to it (nothing in between needs cleanup:
   the interpreter's state is plain memory, and the REPL puts its own stack pointer back) */
typedef void (*tx_body)(void *arg);
static jmp_buf *tx_jb;
static inline int tx_catch(tx_body body, void *arg) {
  jmp_buf jb;
  jmp_buf *prev = tx_jb;
#ifdef TX_HAVE_RT
  size_t sinks = tx_nsinks;       /* an abort inside a string being built (`"#{f(x)}"`) leaves its buffer open: close it, or all later output goes into it */
#endif
  tx_jb = &jb;
  if (setjmp(jb)) {
#ifdef TX_HAVE_RT
    while (tx_nsinks > sinks) { free(tx_sinks[--tx_nsinks].p); tx_sinks[tx_nsinks].p = NULL; tx_sinks[tx_nsinks].n = tx_sinks[tx_nsinks].cap = 0; }
#endif
    tx_jb = prev;
    return 1;
  }
  body(arg);
  tx_jb = prev;
  return 0;
}
static inline int tx_catching(void) { return tx_jb != NULL; }
/* each task of an interpreted program has its own place to come back to after an abort (vm.texel swaps it at every switch) */
static inline uint64_t tx_catch_swap(uint64_t next) { jmp_buf *old = tx_jb; tx_jb = (jmp_buf *)(uintptr_t)next; return (uint64_t)(uintptr_t)old; }
static inline void tx_throw(void) { longjmp(*tx_jb, 1); }

static inline void *tx_dlopen(const char *path) { return dlopen(path, RTLD_NOW | RTLD_GLOBAL); }
static inline void *tx_dlself(void) { return dlopen(NULL, RTLD_NOW); }
static inline void *tx_dlsym(void *h, const char *name) { return dlsym(h, name); }
