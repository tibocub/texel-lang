#include "common.h"
#define TX_TASKS 1
#include "rt.h"
static void yielding(void) { for (;;) tx_fib_suspend(0); }
static void once(void) { tx_fib_suspend(1); }
static void wait0(void) { tx_fib_suspend(0); }
static void parked(void) { for (;;) deep(depth, wait0); }
int main(int argc, char **argv) {
  static uint64_t h[PARKED]; double t, sw, churn, kb; long r; int i;
  depth = argc > 1 ? atoi(argv[1]) : 1024;
  uint64_t f = tx_fib_new(yielding, 0); tx_fib_resume(f);
  t = now(); for (i = 0; i < SWITCHES; i++) tx_fib_resume(f); sw = (now() - t) * 1e9 / (2.0 * SWITCHES);
  t = now(); for (i = 0; i < CHURN; i++) { uint64_t c = tx_fib_new(once, 0); tx_fib_resume(c); tx_fib_free(c); } churn = (now() - t) * 1e9 / CHURN;
  r = rss_kb(); for (i = 0; i < PARKED; i++) { h[i] = tx_fib_new(parked, 0); tx_fib_resume(h[i]); } kb = (rss_kb() - r) / (double)PARKED;
  REPORT("texel today"); return 0;
}
