#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000000;
  bool *flags = malloc((size_t)n + 1);
  memset(flags, 1, (size_t)n + 1);
  int count = 0;
  for (int i = 2; i <= n; i++) {
    if (flags[i]) {
      count++;
      for (int j = i * 2; j <= n; j += i) flags[j] = false;
    }
  }
  printf("%d\n", count);
  free(flags);
  return 0;
}
