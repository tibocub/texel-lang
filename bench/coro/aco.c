#include "common.h"
#include "aco.h"
static void yielding(void) { for (;;) aco_yield(); }
static void once(void) { aco_exit(); }
static void wait0(void) { aco_yield(); }
static void parked(void) { for (;;) deep(depth, wait0); }
int main(int argc, char **argv) {
  static aco_t *h[PARKED]; static aco_share_stack_t *own[PARKED]; double t, sw, sw2, churn, kb; long r; int i, shared = argc > 2;
  depth = argc > 1 ? atoi(argv[1]) : 1024;
  aco_thread_init(NULL);
  aco_t *m = aco_create(NULL, NULL, 0, NULL, NULL);
  aco_share_stack_t *s = aco_share_stack_new(256 * 1024);
  aco_t *f = aco_create(m, s, 0, yielding, NULL); aco_resume(f);
  t = now(); for (i = 0; i < SWITCHES; i++) aco_resume(f); sw = (now() - t) * 1e9 / (2.0 * SWITCHES);
  /* two tasks taking turns on one shared stack: every switch copies */
  aco_t *g = aco_create(m, s, 0, parked, NULL), *g2 = aco_create(m, s, 0, parked, NULL);
  t = now(); for (i = 0; i < SWITCHES / 10; i++) { aco_resume(g); aco_resume(g2); } sw2 = (now() - t) * 1e9 / (4.0 * (SWITCHES / 10));
  t = now(); for (i = 0; i < CHURN; i++) { aco_t *c = aco_create(m, s, 0, once, NULL); aco_resume(c); aco_destroy(c); } churn = (now() - t) * 1e9 / CHURN;
  r = rss_kb(); for (i = 0; i < PARKED; i++) { if (!shared) own[i] = aco_share_stack_new(256 * 1024); h[i] = aco_create(m, shared ? s : own[i], 0, parked, NULL); aco_resume(h[i]); }
  if (shared) aco_resume(f);   /* push the last one's stack out to its own buffer */
  kb = (rss_kb() - r) / (double)PARKED;
  REPORT(shared ? "libaco, shared stack" : "libaco, own stacks");
  if (shared) printf("%-22s switch with copying both ways (%d B of stack): %.1f ns\n", "", depth, sw2);
  return 0;
}
