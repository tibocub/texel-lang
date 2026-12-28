/* C structs with bit-fields and with nameless (anonymous) struct and union members, for tests/texelc/c_bitfields.texel.
   No float array is passed by value (TinyCC, which compiles this for the interpreter, classifies those differently from gcc and clang). */
#include <stdint.h>

struct Flags  { unsigned a : 3; unsigned b : 5; int32_t plain; };
struct Sgn    { int x : 4; int y : 12; unsigned z : 16; };
struct Mix    { uint8_t k; unsigned lo : 4; unsigned hi : 4; uint16_t tail; };
struct Tagged { int32_t kind; union { int32_t i; float f; }; };
struct Vec3   { union { struct { float x, y, z; }; float v[3]; }; };
struct Deep   { uint8_t tag; struct { uint8_t a; union { uint16_t w; uint8_t b[2]; }; }; };

struct Flags flags_make(unsigned a, unsigned b, int32_t plain) { struct Flags f; f.a = a; f.b = b; f.plain = plain; return f; }
unsigned flags_a(const struct Flags *f) { return f->a; }
unsigned flags_b(const struct Flags *f) { return f->b; }
int32_t flags_sum(struct Flags f) { return (int32_t)(f.a + f.b) + f.plain; }

void sgn_set(struct Sgn *s, int x, int y, unsigned z) { s->x = x; s->y = y; s->z = z; }
int sgn_x(const struct Sgn *s) { return s->x; }
int sgn_y(const struct Sgn *s) { return s->y; }
unsigned sgn_z(const struct Sgn *s) { return s->z; }

struct Mix mix_make(int k, unsigned lo, unsigned hi, int tail) { struct Mix m; m.k = (uint8_t)k; m.lo = lo; m.hi = hi; m.tail = (uint16_t)tail; return m; }
int mix_sum(struct Mix m) { return m.k + (int)m.lo * 10 + (int)m.hi * 100 + m.tail * 1000; }

struct Tagged tagged_make(int kind, int i) { struct Tagged t; t.kind = kind; t.i = i; return t; }
int tagged_sum(struct Tagged t) { return t.kind + t.i; }
void tagged_set_float(struct Tagged *t, float f) { t->kind = 2; t->f = f; }
int32_t tagged_i(const struct Tagged *t) { return t->i; }

void vec3_set(struct Vec3 *v, float x, float y, float z) { v->x = x; v->y = y; v->z = z; }
float vec3_second(const struct Vec3 *v) { return v->v[1]; }
float vec3_sum(const struct Vec3 *v) { return v->x + v->y + v->z; }

void deep_set(struct Deep *d, int tag, int a, int w) { d->tag = (uint8_t)tag; d->a = (uint8_t)a; d->w = (uint16_t)w; }
int deep_total(const struct Deep *d) { return d->tag + d->a + d->w; }
int deep_byte1(const struct Deep *d) { return d->b[1]; }

/* A named member of a struct type without a name: C reaches it as `b->inner.x`, and texel as `b.inner.x`: the member needs no C spelling of its type. */
struct Boxed { int32_t kind; struct { int32_t x; } inner; };
int boxed_x(const struct Boxed *b) { return b->inner.x; }
int boxed_set(struct Boxed *b, int x) { b->inner.x = x; return b->inner.x; }

/* A pointer to a struct without a name cannot be written in texel (nor in C, outside this declaration), so the struct stays opaque. */
struct Linked { int32_t kind; struct { int32_t x; } *next; };
int linked_kind(const struct Linked *l) { return l->kind; }
int mix_size(void) { return (int)sizeof(struct Mix); }   /* 4, or 12 where bit-fields are laid out as Windows does */
