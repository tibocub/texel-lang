#include "common.h"
#define MINICORO_IMPL
#define NDEBUG
#include "minicoro.h"
static void yielding(mco_coro *c) { for (;;) mco_yield(c); }
static void once(mco_coro *c) { (void)c; }
static mco_coro *cur;
static void wait0(void) { mco_yield(mco_running()); }
static void parked(mco_coro *c) { (void)c; for (;;) deep(depth, wait0); }
static mco_coro *make(void (*fn)(mco_coro *)) { mco_desc d = mco_desc_init(fn, 0); mco_coro *c; if (mco_create(&c, &d) != MCO_SUCCESS) { puts("create failed"); exit(1); } return c; }
int main(int argc, char **argv) {
  static mco_coro *h[PARKED]; double t, sw, churn, kb; long r; int i;
  depth = argc > 1 ? atoi(argv[1]) : 1024; (void)cur;
  mco_coro *f = make(yielding); mco_resume(f);
  t = now(); for (i = 0; i < SWITCHES; i++) mco_resume(f); sw = (now() - t) * 1e9 / (2.0 * SWITCHES);
  t = now(); for (i = 0; i < CHURN; i++) { mco_coro *c = make(once); mco_resume(c); mco_destroy(c); } churn = (now() - t) * 1e9 / CHURN;
  r = rss_kb(); for (i = 0; i < PARKED; i++) { h[i] = make(parked); mco_resume(h[i]); } kb = (rss_kb() - r) / (double)PARKED;
  REPORT(NAME); return 0;
}
