/* A plain C source file, imported with `import c "lib/mathx.c" as mx`. */
#include <stdint.h>
#include <string.h>

typedef struct { double x, y; } mx_vec;

int mx_add(int a, int b) { return a + b; }

double mx_len2(mx_vec v) { return v.x * v.x + v.y * v.y; }

int64_t mx_sum(const int32_t *p, size_t n) {
  int64_t t = 0;
  for (size_t i = 0; i < n; i++) t += p[i];
  return t;
}

size_t mx_count_a(const char *s) {
  size_t n = 0;
  for (; *s; s++) if (*s == 'a') n++;
  return n;
}

typedef int (*mx_cb)(int);
int mx_apply_twice(mx_cb f, int x) { return f(f(x)); }

#define MX_LIMIT 42
