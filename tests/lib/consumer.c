/* a plain C program using the generated header: the same library, no texel at all */
#include <stdio.h>
#include "vec.h"
int main(void) {
  double a[3] = {1, 2, 3}, b[3] = {4, 5, 6};
  Accumulator *acc = accumulator_new();
  accumulator_add(acc, 1.5);
  accumulator_add(acc, 2.0);
  printf("%g %g\n", dot(a, b, 3), accumulator_total(acc));
  accumulator_release(acc);
  return 0;
}
