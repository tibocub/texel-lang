#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 200;
  int inside = 0;
  for (int py = 0; py < n; py++)
    for (int px = 0; px < n; px++) {
      double cr = 2.0 * (double)px / (double)n - 1.5, ci = 2.0 * (double)py / (double)n - 1.0;
      double zr = 0.0, zi = 0.0;
      int i = 0;
      while (i < 50 && zr * zr + zi * zi <= 4.0) {
        double t = zr * zr - zi * zi + cr;
        zi = 2.0 * zr * zi + ci;
        zr = t;
        i++;
      }
      if (i == 50) inside++;
    }
  printf("%d\n", inside);
  return 0;
}
