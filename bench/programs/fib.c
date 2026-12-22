#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
static int64_t calls = 0;
static int fib(int n) { calls++; return n < 2 ? n : fib(n - 1) + fib(n - 2); }
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 30;
  int r = fib(n);
  printf("%d %lld\n", r, (long long)calls);
  return 0;
}
