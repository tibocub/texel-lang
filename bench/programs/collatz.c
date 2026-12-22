#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
int main(int argc, char **argv) {
  int64_t n = argc > 1 ? atoll(argv[1]) : 100000;
  int64_t best = 0, best_steps = 0;
  for (int64_t start = 1; start < n; start++) {
    int64_t x = start, steps = 0;
    while (x != 1) { x = x % 2 == 0 ? x / 2 : 3 * x + 1; steps++; }
    if (steps > best_steps) { best_steps = steps; best = start; }
  }
  printf("%lld %lld\n", (long long)best, (long long)best_steps);
  return 0;
}
