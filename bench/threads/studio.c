/* studio.texel in C: gcc -O2 -pthread -fopenmp studio.c; ./a.out [frames] [width] [height] */
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
typedef struct { char name[17]; int w, h; uint8_t *pixels; } Frame;
typedef struct { char name[17]; long mean; long histogram[8]; } Record;
static Frame *queue;
static int frames = 100, width = 1280, height = 720, head, tail;
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t c = PTHREAD_COND_INITIALIZER;
static void *camera(void *unused) {
  (void)unused;
  for (int k = 0; k < frames; k++) {
    Frame f = {.w = width, .h = height, .pixels = malloc((size_t)width * height)};
    snprintf(f.name, sizeof f.name, "frame %d", k);
    for (long i = 0; i < (long)width * height; i++) f.pixels[i] = (uint8_t)(((uint32_t)(i + k * 7919L) * 2654435761u) >> 24);
    pthread_mutex_lock(&m); queue[tail++] = f; pthread_cond_signal(&c); pthread_mutex_unlock(&m);
  }
  return 0;
}
static void blur(const uint8_t *src, uint8_t *dst, long w, long h) {
  #pragma omp parallel for
  for (long i = 0; i < w * h; i++) {
    long x = i % w;
    if (i >= w && i < w * (h - 1) && x > 0 && x < w - 1)
      dst[i] = (uint8_t)((src[i-w-1] + src[i-w] + src[i-w+1] + src[i-1] + src[i] + src[i+1] + src[i+w-1] + src[i+w] + src[i+w+1]) / 9);
    else dst[i] = src[i];
  }
}
static long ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
int main(int argc, char **argv) {
  if (argc > 1) frames = atoi(argv[1]);
  if (argc > 2) width = atoi(argv[2]);
  if (argc > 3) height = atoi(argv[3]);
  long t0 = ms(), n = (long)width * height, means = 0, dark = 0;
  queue = malloc((size_t)frames * sizeof *queue);
  Record *records = calloc((size_t)frames, sizeof *records);
  uint8_t *out = calloc((size_t)n, 1);
  pthread_t cam; pthread_create(&cam, 0, camera, 0);
  for (int k = 0; k < frames; k++) {
    pthread_mutex_lock(&m); while (head == tail) pthread_cond_wait(&c, &m); Frame f = queue[head++]; pthread_mutex_unlock(&m);
    blur(f.pixels, out, f.w, f.h);
    long total = 0;
    #pragma omp parallel for reduction(+:total)
    for (long i = 0; i < n; i++) total += out[i];
    Record *r = &records[k];
    snprintf(r->name, sizeof r->name, "%s", f.name);
    r->mean = total / n;
    for (long i = 0; i < n; i++) r->histogram[out[i] >> 5]++;
    free(f.pixels);
  }
  pthread_join(cam, 0);
  for (int k = 0; k < frames; k++) { means += records[k].mean; dark += records[k].histogram[0]; }
  printf("%d frames, mean %ld, dark %ld\n", frames, means, dark);
  printf("%ld ms\n", ms() - t0);
  return 0;
}
