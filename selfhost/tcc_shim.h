/* TinyCC's libtcc, loaded at run time (never linked or embedded: it is LGPL), wrapped so texel code sees only pointers and ints.
   Mirrors compiler/tccjit.nim; selfhost/tcc.texel imports this as `tc`. */
#include <dlfcn.h>
#include <string.h>

/* texel's `c.char*` is a plain `char*`, so a texel error callback takes `char *`; it is called through a trampoline that drops the const */
typedef void (*tx_tcc_err)(void *opaque, char *msg);
typedef void (*tx_tcc_err_c)(void *opaque, const char *msg);

typedef struct tx_tccapi {
  void *(*tcc_new)(void);
  void (*tcc_delete)(void *);
  void (*tcc_set_lib_path)(void *, const char *);
  void (*tcc_set_error_func)(void *, void *, tx_tcc_err_c);
  int (*tcc_add_include_path)(void *, const char *);
  void (*tcc_define_symbol)(void *, const char *, const char *);
  int (*tcc_set_output_type)(void *, int);
  int (*tcc_add_library_path)(void *, const char *);
  int (*tcc_add_library)(void *, const char *);
  int (*tcc_compile_string)(void *, const char *);
  int (*tcc_run)(void *, int, char **);
  int (*tcc_add_file)(void *, const char *);
  int (*tcc_relocate)(void *, void *);
  void *(*tcc_get_symbol)(void *, const char *);
} tx_tccapi;

static inline int tx_tcc_sym(void *lib, const char *name, void *slot, size_t n) {
  void *p = dlsym(lib, name);                     /* ISO C has no cast from an object pointer to a function pointer: copy the bits */
  if (!p) return 0;
  memcpy(slot, &p, n);
  return 1;
}

/* fill `api` from the library at `path`; 1 when every function is there */
static inline int tx_tcc_load(tx_tccapi *api, const char *path) {
  void *lib = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
  if (!lib) return 0;
  int ok = 1;
#define TX_SYM(n) ok = tx_tcc_sym(lib, #n, &api->n, sizeof api->n) && ok
  TX_SYM(tcc_new); TX_SYM(tcc_delete); TX_SYM(tcc_set_lib_path); TX_SYM(tcc_set_error_func); TX_SYM(tcc_add_include_path);
  TX_SYM(tcc_define_symbol); TX_SYM(tcc_set_output_type); TX_SYM(tcc_add_library_path); TX_SYM(tcc_add_library);
  TX_SYM(tcc_compile_string); TX_SYM(tcc_run); TX_SYM(tcc_add_file); TX_SYM(tcc_relocate); TX_SYM(tcc_get_symbol);
#undef TX_SYM
  return ok;
}

static inline void *tx_tcc_new(tx_tccapi *a) { return a->tcc_new(); }
static inline void tx_tcc_set_lib_path(tx_tccapi *a, void *s, const char *p) { a->tcc_set_lib_path(s, p); }
static tx_tcc_err tx_tcc_cb;                     /* the callback of the compile in progress (compiles run one after another) */
static void tx_tcc_tramp(void *o, const char *m) { tx_tcc_cb(o, (char *)m); }
static inline void tx_tcc_set_err(tx_tccapi *a, void *s, tx_tcc_err f) { tx_tcc_cb = f; a->tcc_set_error_func(s, NULL, tx_tcc_tramp); }
static inline int tx_tcc_add_include(tx_tccapi *a, void *s, const char *p) { return a->tcc_add_include_path(s, p); }
static inline void tx_tcc_define(tx_tccapi *a, void *s, const char *k, const char *v) { a->tcc_define_symbol(s, k, v); }
static inline int tx_tcc_output_memory(tx_tccapi *a, void *s) { return a->tcc_set_output_type(s, 1); }   /* TCC_OUTPUT_MEMORY */
static inline int tx_tcc_add_lib_path(tx_tccapi *a, void *s, const char *p) { return a->tcc_add_library_path(s, p); }
static inline int tx_tcc_add_lib(tx_tccapi *a, void *s, const char *n) { return a->tcc_add_library(s, n); }
static inline int tx_tcc_compile(tx_tccapi *a, void *s, const char *src) { return a->tcc_compile_string(s, src); }
static inline int tx_tcc_add_file(tx_tccapi *a, void *s, const char *f) { return a->tcc_add_file(s, f); }
static inline int tx_tcc_run(tx_tccapi *a, void *s, int argc, char **argv) { return a->tcc_run(s, argc, argv); }
/* 0.9.27 wants (s, TCC_RELOCATE_AUTO = (void *)1); newer versions ignore the second argument */
static inline int tx_tcc_relocate(tx_tccapi *a, void *s) { return a->tcc_relocate(s, (void *)1); }
static inline void *tx_tcc_symbol(tx_tccapi *a, void *s, const char *n) { return a->tcc_get_symbol(s, n); }
static inline tx_tccapi *tx_tcc_api_new(void) { static tx_tccapi api; return &api; }
