#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
static void quicksort(int *a, int lo, int hi) {
  int i = lo, j = hi, p = a[(lo + hi) / 2];
  while (i <= j) {
    while (a[i] < p) i++;
    while (a[j] > p) j--;
    if (i <= j) { int t = a[i]; a[i] = a[j]; a[j] = t; i++; j--; }
  }
  if (lo < j) quicksort(a, lo, j);
  if (i < hi) quicksort(a, i, hi);
}
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000;
  int *a = malloc(sizeof(int) * n);
  int64_t x = 12345;
  for (int i = 0; i < n; i++) { x = (x * 48271) % 2147483647LL; a[i] = (int)(x % 1000000); }
  quicksort(a, 0, n - 1);
  int64_t sum = 0;
  for (int i = 0; i < n; i++) sum += (int64_t)a[i] * (i % 10 + 1);
  printf("%lld %d %d\n", (long long)sum, a[0], a[n - 1]);
  return 0;
}
