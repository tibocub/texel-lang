/* loops.texel in C with OpenMP: gcc -O2 -fopenmp */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#define SHORT 1000
#define BIG 10000000
#define UNEVEN 20000
static long ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static long steps(long i) { long x = i; for (long k = 0; k < i; k++) x = (long)(((unsigned long)x * 31 + (unsigned long)k) & 0xffff); return x; }
int main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "short";
  long *a = malloc(BIG * sizeof *a), *out = calloc(UNEVEN, sizeof *out), total = 0;
  for (long i = 0; i < BIG; i++) a[i] = i & 255;
  long t0 = ms();
  if (!strcmp(mode, "short") || !strcmp(mode, "short-par")) {
    int par = !strcmp(mode, "short-par");
    for (int round = 0; round < 20000; round++) {
      if (par) {
        #pragma omp parallel for
        for (int i = 0; i < SHORT; i++) out[i] += a[i];
      } else for (int i = 0; i < SHORT; i++) out[i] += a[i];
      __asm__ volatile("" ::: "memory");   /* or gcc merges the rounds */
    }
    total = out[SHORT - 1];
  } else if (!strcmp(mode, "sum")) {
    for (int round = 0; round < 20; round++) {
      for (long i = 0; i < BIG; i++) total += a[i] * (i & 7);
      __asm__ volatile("" ::: "memory");
    }
  } else if (!strcmp(mode, "sum-par")) {
    for (int round = 0; round < 20; round++) {
      long part = 0;
      #pragma omp parallel for reduction(+:part)
      for (long i = 0; i < BIG; i++) part += a[i] * (i & 7);
      total += part;
    }
  } else if (!strcmp(mode, "uneven")) {
    for (long i = 0; i < UNEVEN; i++) out[i] = steps(i);
    total = out[UNEVEN - 1];
  } else if (!strcmp(mode, "uneven-par")) {
    #pragma omp parallel for
    for (long i = 0; i < UNEVEN; i++) out[i] = steps(i);
    total = out[UNEVEN - 1];
  } else {
    #pragma omp parallel for schedule(dynamic, 64)
    for (long i = 0; i < UNEVEN; i++) out[i] = steps(i);
    total = out[UNEVEN - 1];
  }
  printf("C %s %ld ms result=%ld\n", mode, ms() - t0, total);
  return 0;
}
