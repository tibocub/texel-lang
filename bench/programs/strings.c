#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 1000;
  size_t cap = 16, len = 0;
  char *s = malloc(cap);
  char tmp[16];
  for (int i = 0; i < n; i++) {
    int m = snprintf(tmp, sizeof tmp, "%d ", i);
    if (len + (size_t)m > cap) { while (len + (size_t)m > cap) cap *= 2; s = realloc(s, cap); }
    memcpy(s + len, tmp, (size_t)m);
    len += (size_t)m;
  }
  int64_t words = 0, digits = 0;
  for (size_t i = 0; i < len; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c >= '0' && c <= '9') digits += c - '0';
    else if (c == ' ') words++;
  }
  printf("%zu %lld %lld\n", len, (long long)words, (long long)digits);
  return 0;
}
