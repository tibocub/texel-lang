#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 7;
  int *perm1 = malloc(sizeof(int) * (n + 1)), *perm = malloc(sizeof(int) * (n + 1)), *count = malloc(sizeof(int) * (n + 1));
  for (int i = 0; i < n; i++) { perm1[i] = i; perm[i] = 0; count[i] = 0; }
  int max_flips = 0, checksum = 0, perm_count = 0, r = n, done = 0;
  while (!done) {
    while (r != 1) { count[r - 1] = r; r--; }
    for (int i = 0; i < n; i++) perm[i] = perm1[i];
    int flips = 0, k = perm[0];
    while (k != 0) {
      int i = 0, j = k;
      while (i < j) { int t = perm[i]; perm[i] = perm[j]; perm[j] = t; i++; j--; }
      flips++;
      k = perm[0];
    }
    if (flips > max_flips) max_flips = flips;
    checksum += perm_count % 2 == 0 ? flips : -flips;
    int more = 1;
    while (more && !done) {
      if (r == n) done = 1;
      else {
        int p0 = perm1[0];
        for (int i = 0; i < r; i++) perm1[i] = perm1[i + 1];
        perm1[r] = p0;
        count[r]--;
        if (count[r] > 0) more = 0; else r++;
      }
    }
    perm_count++;
  }
  printf("%d %d\n", checksum, max_flips);
  return 0;
}
