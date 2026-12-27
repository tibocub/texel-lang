/* the same `bytes` pipeline in C. `move`: the pointer is handed over (what a checked move would do). `copy`: each send copies. */
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#define N 500
#define SIZE 1048576
typedef struct { uint8_t *item[N + 1]; int head, tail; pthread_mutex_t m; pthread_cond_t c; } Q;
static Q qa = {.m = PTHREAD_MUTEX_INITIALIZER, .c = PTHREAD_COND_INITIALIZER}, qb = {.m = PTHREAD_MUTEX_INITIALIZER, .c = PTHREAD_COND_INITIALIZER};
static int copying;
static void put(Q *q, uint8_t *p) {
  if (p && copying) { uint8_t *d = malloc(SIZE); memcpy(d, p, SIZE); free(p); p = d; }
  pthread_mutex_lock(&q->m); q->item[q->tail++] = p; pthread_cond_signal(&q->c); pthread_mutex_unlock(&q->m);
}
static uint8_t *get(Q *q) {
  pthread_mutex_lock(&q->m); while (q->head == q->tail) pthread_cond_wait(&q->c, &q->m);
  uint8_t *p = q->item[q->head++]; pthread_mutex_unlock(&q->m); return p;
}
static void *producer(void *x) {
  (void)x;
  for (int k = 0; k < N; k++) { uint8_t *m = malloc(SIZE); for (int i = 0; i < SIZE; i++) m[i] = (uint8_t)i; m[0] = (uint8_t)k; put(&qa, m); }
  put(&qa, 0); return 0;
}
static void *worker(void *x) {
  (void)x; uint8_t *m;
  while ((m = get(&qa))) { for (int i = 0; i < SIZE; i++) m[i] ^= 255; put(&qb, m); }
  put(&qb, 0); return 0;
}
int main(int argc, char **argv) {
  copying = argc > 1 && !strcmp(argv[1], "copy");
  struct timespec a, b; clock_gettime(CLOCK_MONOTONIC, &a);
  pthread_t p, w; pthread_create(&p, 0, producer, 0); pthread_create(&w, 0, worker, 0);
  uint64_t sum = 0; uint8_t *m;
  while ((m = get(&qb))) { sum += (uint64_t)m[0] + m[SIZE - 1]; free(m); }
  pthread_join(p, 0); pthread_join(w, 0);
  clock_gettime(CLOCK_MONOTONIC, &b);
  printf("C %s %ld ms sum=%llu\n", copying ? "copy" : "move", (b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000, (unsigned long long)sum);
  return 0;
}
