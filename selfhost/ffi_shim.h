/* libffi and the dynamic loader, wrapped so texel code sees only pointers and ints (the interpreter in selfhost/vm.texel imports this as `ff`).
   Mirrors compiler/ffi.nim. A callback written in texel has the plain signature `void (*)(void *ret, void **args, void *user)`. */
#include <ffi.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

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

/* call `fn`; `nfixed` < 0: not variadic. 0 if libffi rejects the signature */
static inline int tx_ffi_call(void *fn, ffi_type *ret, int n, ffi_type **types, void **args, int nfixed, void *retbuf) {
  ffi_cif cif;
  ffi_status st = nfixed >= 0 ? ffi_prep_cif_var(&cif, FFI_DEFAULT_ABI, (unsigned)nfixed, (unsigned)n, ret, types)
                              : ffi_prep_cif(&cif, FFI_DEFAULT_ABI, (unsigned)n, ret, types);
  if (st != FFI_OK) return 0;
  void (*f)(void);
  memcpy(&f, &fn, sizeof f);                    /* ISO C has no cast from an object pointer to a function pointer */
  ffi_call(&cif, f, retbuf, args);
  return 1;
}

typedef struct { tx_cb cb; void *user; } tx_cbrec;
static void tx_closure_tramp(ffi_cif *cif, void *ret, void **args, void *user) {
  tx_cbrec *r = (tx_cbrec *)user;
  (void)cif;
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
  if (ffi_prep_closure_loc(clo, cif, tx_closure_tramp, r, code) != FFI_OK) return NULL;
  return code;
}

static inline void *tx_dlopen(const char *path) { return dlopen(path, RTLD_NOW | RTLD_GLOBAL); }
static inline void *tx_dlself(void) { return dlopen(NULL, RTLD_NOW); }
static inline void *tx_dlsym(void *h, const char *name) { return dlsym(h, name); }
