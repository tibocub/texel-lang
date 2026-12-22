#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
static int is_space(int c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }
static int is_digit(int c) { return c >= '0' && c <= '9'; }
static int is_alpha(int c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
static int is_alnum(int c) { return is_alpha(c) || is_digit(c); }
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 100;
  const char *snippet = "fn compute_total(items, rate) { let x1 = items[i] * 3.14 + rate; if (x1 >= 100) return x1 - 42; }\n";
  size_t sl = strlen(snippet), len = sl * (size_t)n;
  char *s = malloc(len + 1);
  for (int i = 0; i < n; i++) memcpy(s + (size_t)i * sl, snippet, sl);
  size_t i = 0;
  int idents = 0, numbers = 0, puncts = 0;
  int64_t h = 0;
  while (i < len) {
    int c = (unsigned char)s[i];
    if (is_space(c)) i++;
    else if (is_alpha(c) || c == '_') {
      while (i < len && (is_alnum((unsigned char)s[i]) || s[i] == '_')) { h = (h * 31 + (unsigned char)s[i]) % 1000003; i++; }
      idents++;
    } else if (is_digit(c)) {
      while (i < len && (is_digit((unsigned char)s[i]) || s[i] == '.')) i++;
      numbers++;
    } else { puncts++; i++; }
  }
  printf("%d %d %d %lld\n", idents, numbers, puncts, (long long)h);
  return 0;
}
