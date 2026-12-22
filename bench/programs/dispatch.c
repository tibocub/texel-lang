#include <stdio.h>
#include <stdlib.h>
typedef struct Shape Shape;
struct Shape { double (*area)(const Shape *); double a, b; };
static double sq_area(const Shape *s) { return s->a * s->a; }
static double rect_area(const Shape *s) { return s->a * s->b; }
static double tri_area(const Shape *s) { return 0.5 * s->a * s->b; }
int main(int argc, char **argv) {
  int sweeps = argc > 1 ? atoi(argv[1]) : 10;
  Shape *shapes = malloc(sizeof(Shape) * 1000);
  for (int i = 0; i < 1000; i++) {
    int k = i % 3;
    if (k == 0) shapes[i] = (Shape){sq_area, (double)(i % 10 + 1), 0};
    else if (k == 1) shapes[i] = (Shape){rect_area, (double)(i % 7 + 1), (double)(i % 5 + 1)};
    else shapes[i] = (Shape){tri_area, (double)(i % 9 + 1), (double)(i % 4 + 1)};
  }
  double total = 0.0;
  for (int r = 0; r < sweeps; r++)
    for (int i = 0; i < 1000; i++) total += shapes[i].area(&shapes[i]);
  printf("%.1f\n", total);
  return 0;
}
