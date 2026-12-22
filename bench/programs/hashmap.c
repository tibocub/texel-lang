#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
/* open addressing, linear probing, keys are non-negative ints (-1 = empty) */
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000;
  size_t cap = 8;
  while (cap < (size_t)n * 2) cap *= 2;
  int *keys = malloc(sizeof(int) * cap), *vals = calloc(cap, sizeof(int));
  for (size_t i = 0; i < cap; i++) keys[i] = -1;
  int64_t x = 12345;
  size_t distinct = 0;
  for (int i = 0; i < n; i++) {
    x = (x * 48271) % 2147483647LL;
    int k = (int)((x / 8) % n);
    size_t h = ((uint64_t)k * 0x9E3779B97F4A7C15ull) >> 20 & (cap - 1);
    while (keys[h] != -1 && keys[h] != k) h = (h + 1) & (cap - 1);
    if (keys[h] == -1) { keys[h] = k; distinct++; }
    vals[h]++;
  }
  int64_t sum = 0;
  for (size_t i = 0; i < cap; i++) if (keys[i] != -1) sum += (int64_t)vals[i] * vals[i];
  printf("%lld %zu\n", (long long)sum, distinct);
  return 0;
}
