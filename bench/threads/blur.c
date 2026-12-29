/* the same blur in C: `./a.out one`, `inplace` (4 pthreads over the same buffers) or `omp` (OpenMP, build with -fopenmp) */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#define W 3840
#define H 2160
#define PASSES 20
#define T 4
typedef struct { const uint8_t *src; uint8_t *dst; int from, to; } Band;
static void *band(void *p) {
  Band *b = p;
  for (int y = b->from; y < b->to; y++) for (int x = 1; x < W - 1; x++) {
    const uint8_t *s = b->src + (size_t)y * W + x;
    b->dst[(size_t)y * W + x] = (uint8_t)((s[-W-1] + s[-W] + s[-W+1] + s[-1] + s[0] + s[1] + s[W-1] + s[W] + s[W+1]) / 9);
  }
  return 0;
}
static long ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
int main(int argc, char **argv) {
  uint8_t *src = malloc(W * H), *dst = malloc(W * H);
  for (int i = 0; i < W * H; i++) src[i] = dst[i] = (uint8_t)((int32_t)((uint32_t)i * 2654435761u) >> 8);
  int par = argc > 1 && !strcmp(argv[1], "inplace");
  int omp = argc > 1 && !strcmp(argv[1], "omp");
  long t0 = ms();
  for (int p = 0; p < PASSES; p++) {
    if (par) {
      pthread_t th[T]; Band b[T];
      for (int k = 0; k < T; k++) { b[k] = (Band){src, dst, 1 + k * (H - 2) / T, 1 + (k + 1) * (H - 2) / T}; pthread_create(&th[k], 0, band, &b[k]); }
      for (int k = 0; k < T; k++) pthread_join(th[k], 0);
    } else if (omp) {
      #pragma omp parallel for
      for (int y = 1; y < H - 1; y++) { Band b = {src, dst, y, y + 1}; band(&b); }
    } else { Band b = {src, dst, 1, H - 1}; band(&b); }
    uint8_t *tmp = src; src = dst; dst = tmp;
  }
  long took = ms() - t0;
  uint64_t sum = 0; for (int i = 0; i < W * H; i++) sum += src[i];
  printf("C %s %ld ms sum=%llu\n", par ? "inplace" : omp ? "omp" : "one", took, (unsigned long long)sum);
  return 0;
}
