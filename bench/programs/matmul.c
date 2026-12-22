#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 100;
  double *a = malloc(sizeof(double) * n * n), *b = malloc(sizeof(double) * n * n), *c = malloc(sizeof(double) * n * n);
  for (int i = 0; i < n; i++)
    for (int j = 0; j < n; j++) {
      a[i * n + j] = (double)((i + j) % 10 + 1) * 0.25;
      b[i * n + j] = (double)((i * 2 + j) % 7 + 1) * 0.5;
      c[i * n + j] = 0.0;
    }
  for (int i = 0; i < n; i++)
    for (int j = 0; j < n; j++) {
      double s = 0.0;
      for (int k = 0; k < n; k++) s += a[i * n + k] * b[k * n + j];
      c[i * n + j] = s;
    }
  double trace = 0.0;
  for (int i = 0; i < n; i++) trace += c[i * n + i];
  printf("%.3f %.3f\n", trace, c[n * n - 1]);
  return 0;
}
