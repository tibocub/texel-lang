#include <stdio.h>
#include <stdlib.h>
#include <math.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000;
  double s = 0.0;
  for (int i = 0; i < n; i++) s += sqrt((double)i);
  printf("%.3f\n", s);
  return 0;
}
