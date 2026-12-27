#include <stdio.h>
#include <stdlib.h>
#define MINICORO_IMPL
#include "minicoro.h"
static double total;
static int down(mco_coro *c, int n) { volatile double d = n * 0.5; int r; if (n == 0) { mco_yield(c); return 0; } r = down(c, n - 1); total += d; return r + 1; }
static void body(mco_coro *c) { double a = 1.5, b = 2.25; int i; for (i = 0; i < 3; i++) { if (down(c, 50) != 50) exit(2); a += b; } if (a != 8.25) exit(3); }
int main(void) {
  mco_coro *t[20]; int i, live = 20;
  for (i = 0; i < 20; i++) { mco_desc d = mco_desc_init(body, 0); if (mco_create(&t[i], &d) != MCO_SUCCESS) return 4; }
  while (live) for (i = 0; i < 20; i++) if (t[i] && mco_resume(t[i]) == MCO_SUCCESS && mco_status(t[i]) == MCO_DEAD) { mco_destroy(t[i]); t[i] = 0; live--; }
  printf("%s\n", total == 38250.0 ? "ok" : "WRONG"); return 0;
}
