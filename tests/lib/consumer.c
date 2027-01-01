/* a plain C program using the generated header: the same library, no texel at all */
#include <stdio.h>
#include <pthread.h>
#include "vec.h"
/* each thread sees its own globals: 200 calls make 400 */
static void *caller(void *wrong) {
  long last = 0;
  for (int i = 0; i < 200; i++) last = remember(500);
  if (last != 400) *(int *)wrong = 1;
  return NULL;
}
int main(void) {
  pthread_t t[4];
  int wrong[4] = {0};
  int bad = 0;
  for (int i = 0; i < 4; i++) pthread_create(&t[i], NULL, caller, &wrong[i]);
  for (int i = 0; i < 4; i++) { pthread_join(t[i], NULL); bad += wrong[i]; }
  if (remember(1) != 2 || bad) { printf("threads wrong: %d\n", bad); return 1; }
  double a[3] = {1, 2, 3}, b[3] = {4, 5, 6};
  Accumulator *acc = accumulator_new();
  accumulator_add(acc, 1.5);
  accumulator_add(acc, 2.0);
  printf("%g %g\n", dot(a, b, 3), accumulator_total(acc));
  accumulator_release(acc);
  return 0;
}
