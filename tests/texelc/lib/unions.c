/* C unions of every size and class the System V ABI tells apart, for tests/texelc/c_unions.texel: passed and returned by value, by pointer,
   and inside a struct. No member is an array of floats: TinyCC, which compiles this file for the interpreter, classifies those as integers where gcc
   and clang use a floating-point register, so a union with one would not be called the way the ABI says (checked by hand against a gcc build). */
#include <stdint.h>

union Num   { int32_t i; float f; uint8_t b[4]; };                    /* 4 bytes, INTEGER                         */
union Wide  { double d; int64_t l; };                                 /* 8 bytes, a double and an integer: INTEGER */
struct Fp   { float a, b; };
union Pair  { struct Fp f; double d; };                               /* 8 bytes, only floats: SSE                */
struct Xy   { double x, y; };
struct Yx   { double y, x; };
union Vec   { struct Xy p; struct Yx r; };                            /* 16 bytes, only floats: SSE, SSE          */
union Mixed { struct Xy p; int64_t l[2]; };                           /* 16 bytes, floats and integers            */
union Big   { int64_t l[3]; double d[3]; };                           /* 24 bytes: passed in memory               */
union Seven { uint8_t b[7]; };                                        /* 7 bytes, alignment 1                     */
struct Holder { int32_t tag; union Num n; };

union Num num_from_int(int32_t i) { union Num n; n.i = i; return n; }
union Num num_from_float(float f) { union Num n; n.f = f; return n; }
int32_t num_int(union Num n) { return n.i; }
float num_float(union Num n) { return n.f; }
int32_t num_byte(union Num n, int k) { return n.b[k]; }
void num_set_int(union Num *n, int32_t i) { n->i = i; }

union Wide wide_from_double(double d) { union Wide w; w.d = d; return w; }
int64_t wide_long(union Wide w) { return w.l; }
double wide_double(union Wide w) { return w.d; }

union Pair pair_from_floats(float a, float b) { union Pair p; p.f.a = a; p.f.b = b; return p; }
float pair_sum(union Pair p) { return p.f.a + p.f.b; }
double pair_double(union Pair p) { return p.d; }

union Vec vec_make(double x, double y) { union Vec v; v.p.x = x; v.p.y = y; return v; }
double vec_dot(union Vec a, union Vec b) { return a.p.x * b.p.x + a.p.y * b.p.y; }

union Mixed mixed_from_longs(int64_t a, int64_t b) { union Mixed m; m.l[0] = a; m.l[1] = b; return m; }
int64_t mixed_sum(union Mixed m) { return m.l[0] + m.l[1]; }
double mixed_x(union Mixed m) { return m.p.x; }

union Big big_make(int64_t a, int64_t b, int64_t c) { union Big v; v.l[0] = a; v.l[1] = b; v.l[2] = c; return v; }
int64_t big_sum(union Big v) { return v.l[0] + v.l[1] + v.l[2]; }

union Seven seven_make(int k) { union Seven s; for (int i = 0; i < 7; i++) s.b[i] = (uint8_t)(k + i); return s; }
int32_t seven_sum(union Seven s) { int32_t t = 0; for (int i = 0; i < 7; i++) t += s.b[i]; return t; }

struct Holder holder_make(int32_t tag, union Num n) { struct Holder h; h.tag = tag; h.n = n; return h; }
int32_t holder_total(struct Holder h) { return h.tag + h.n.i; }
int32_t holder_ptr_total(const struct Holder *h) { return h->tag + h->n.i; }

/* Structs texel cannot list the members of: it can still pass pointers to them (and says why it cannot build or read one). */
struct Bits   { unsigned a : 3; unsigned b : 5; int32_t plain; };
struct Tagged { int32_t kind; union { int32_t i; float f; }; };
int32_t bits_plain(const struct Bits *b) { return b->plain; }
int32_t tagged_kind(const struct Tagged *t) { return t->kind; }
