/* texel runtime, version 0. Plain ISO C11. GNU/Clang built-ins are used only when
 * present (define TX_PORTABLE to force the portable code). The semantics here are the
 * ones written down in compiler/ir.nim; a texel program that would hit C's undefined
 * behavior stops with "texel: <what> at <file>:<line>" and exit status 101 instead. */
#ifndef TEXEL_RT_H
#define TEXEL_RT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { const char *p; size_t n; } tx_str;
#define TX_STR(lit) ((tx_str){ (lit), sizeof(lit) - 1 })

static int tx_panicking = 0;
static inline _Noreturn void tx_panic(const char *what, const char *loc) {
  tx_panicking = 1;
  fflush(stdout);
  fprintf(stderr, "texel: %s at %s\n", what, loc);
  exit(101);
}

/* alloc(T, n): zeroed memory; calloc itself rejects n * size overflow. alloc(T, 0) is a valid pointer. */
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Walloc-size-larger-than="  /* a constant too-large count is a texel abort, not a C error */
#endif
static inline void *tx_alloc(size_t n, size_t size, const char *loc) {
  void *p = calloc(n ? n : 1, size ? size : 1);
  if (!p) tx_panic("out of memory", loc);
  return p;
}
#if defined(__GNUC__) && !defined(__clang__)
#pragma GCC diagnostic pop
#endif

/* ---- signed integers narrower than 64 bits: compute in int64_t and range-check ---- */
#define TX_SIGNED_NARROW(N, T, MIN, MAX, BITS)                                          \
  static inline T tx_add_##N(T a, T b, const char *loc) {                               \
    int64_t r = (int64_t)a + (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }                                                                      \
  static inline T tx_sub_##N(T a, T b, const char *loc) {                               \
    int64_t r = (int64_t)a - (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }                                                                      \
  static inline T tx_mul_##N(T a, T b, const char *loc) {                               \
    int64_t r = (int64_t)a * (int64_t)b;                                                \
    if (r < (MIN) || r > (MAX)) tx_panic("integer overflow", loc);                      \
    return (T)r; }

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
/* Generated helpers a program may not use; only a warning-silencer, never behaviour. */
#if (defined(__GNUC__) || defined(__clang__)) && !defined(TX_PORTABLE)
#define TX_UNUSED __attribute__((unused))
#else
#define TX_UNUSED
#endif

#if (defined(__GNUC__) || defined(__clang__)) && !defined(TX_PORTABLE)
static inline int64_t tx_add_i64(int64_t a, int64_t b, const char *loc) {
  int64_t r; if (__builtin_add_overflow(a, b, &r)) tx_panic("integer overflow", loc); return r; }
static inline int64_t tx_sub_i64(int64_t a, int64_t b, const char *loc) {
  int64_t r; if (__builtin_sub_overflow(a, b, &r)) tx_panic("integer overflow", loc); return r; }
static inline int64_t tx_mul_i64(int64_t a, int64_t b, const char *loc) {
  int64_t r; if (__builtin_mul_overflow(a, b, &r)) tx_panic("integer overflow", loc); return r; }
#else
static inline int64_t tx_add_i64(int64_t a, int64_t b, const char *loc) {
  if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) tx_panic("integer overflow", loc);
  return a + b; }
static inline int64_t tx_sub_i64(int64_t a, int64_t b, const char *loc) {
  if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) tx_panic("integer overflow", loc);
  return a - b; }
static inline int64_t tx_mul_i64(int64_t a, int64_t b, const char *loc) {
  if (a > 0) { if (b > 0 ? a > INT64_MAX / b : b < INT64_MIN / a) tx_panic("integer overflow", loc); }
  else { if (b > 0 ? a < INT64_MIN / b : (a != 0 && b < INT64_MAX / a)) tx_panic("integer overflow", loc); }
  return a * b; }
#endif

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

/* ---- output ---- */
static inline void tx_write_str(tx_str s) { fwrite(s.p, 1, s.n, stdout); }
static inline void tx_write_i64(int64_t v) { printf("%lld", (long long)v); }
static inline void tx_write_u64(uint64_t v) { printf("%llu", (unsigned long long)v); }
static inline void tx_write_f64(double v, int digits) {
  if (digits >= 0) printf("%.*f", digits, v); else printf("%g", v); }
static inline void tx_write_bool(bool b) { fputs(b ? "true" : "false", stdout); }
static inline void tx_newline(void) { putchar('\n'); }

/* ---- counted objects (classes). Naive, non-atomic reference counting.
 * An object starts with count 1 (owned by whoever received it). tx_release_ frees it at 0 by
 * calling its drop function, which releases the object's own references and frees it.
 * Drops triggered while a drop is running are queued, so freeing a long chain never recurses. */
typedef struct tx_obj { int32_t rc; void (*drop)(void *); } tx_obj;

static long tx_live = 0;                 /* objects alive now; checked at exit with -DTX_LEAKCHECK */
static void **tx_pending = NULL;
static size_t tx_npending = 0, tx_cappending = 0;
static int tx_in_drop = 0;

static inline void *tx_new_obj(size_t size, void (*drop)(void *), const char *loc) {
  tx_obj *o = (tx_obj *)calloc(1, size);
  if (!o) tx_panic("out of memory", loc);
  o->rc = 1;
  o->drop = drop;
  tx_live++;
  return o;
}
static inline void tx_free_obj(void *p) { tx_live--; free(p); }
static inline void *tx_retain_(void *p) { if (p) ((tx_obj *)p)->rc++; return p; }
static inline void tx_release_(void *p) {
  if (!p || --((tx_obj *)p)->rc != 0) return;
  if (tx_in_drop) {
    if (tx_npending == tx_cappending) {
      tx_cappending = tx_cappending ? tx_cappending * 2 : 64;
      tx_pending = (void **)realloc(tx_pending, tx_cappending * sizeof(void *));
      if (!tx_pending) { fputs("texel: out of memory\n", stderr); exit(101); }
    }
    tx_pending[tx_npending++] = p;
    return;
  }
  tx_in_drop = 1;
  ((tx_obj *)p)->drop(p);
  while (tx_npending) { void *q = tx_pending[--tx_npending]; ((tx_obj *)q)->drop(q); }
  tx_in_drop = 0;
}
static inline void *tx_nn(void *p, const char *loc) {
  if (!p) tx_panic("null reference", loc);
  return p;
}
#ifdef TX_LEAKCHECK
static void tx_leakcheck(void) {
  if (tx_live != 0 && !tx_panicking) {
    fflush(stdout);
    fprintf(stderr, "texel: leak: %ld object(s) never released\n", tx_live);
    _Exit(102);
  }
}
#endif

#endif
