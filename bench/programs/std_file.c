#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000;
  const char *path = "build/bench/std_file_c.tmp";
  long long total = 0;
  for (int round = 0; round < 20; round++) {
    size_t cap = (size_t)n * 16 + 16, len = 0;
    char *text = malloc(cap);
    for (int i = 0; i < n; i++) len += (size_t)snprintf(text + len, cap - len, "row %d\n", i);
    FILE *f = fopen(path, "wb");
    fwrite(text, 1, len, f);
    fclose(f);
    char *back = malloc(len);
    f = fopen(path, "rb");
    size_t got = fread(back, 1, len, f);
    fclose(f);
    for (size_t i = 0; i < got; i++) total += back[i] == '\n';
    total += (long long)got;
    free(text);
    free(back);
  }
  remove(path);
  printf("%lld\n", total);
  return 0;
}
