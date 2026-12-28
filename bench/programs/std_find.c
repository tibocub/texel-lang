#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 100;
  size_t len = 9000 + 6;
  char *s = malloc(len + 1);
  for (int i = 0; i < 1000; i++) memcpy(s + i * 9, "abcdefgh ", 9);
  memcpy(s + 9000, "needle", 7);
  long long t = 0;
  for (int i = 0; i < n; i++) t += strstr(s + i % 7, "needle") - s;
  printf("%lld\n", t);
  free(s);
  return 0;
}
