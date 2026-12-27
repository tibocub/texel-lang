/* Reference counting and the cycle collector in runtime/rt.h, on every case there is for NODES objects with two counted fields each:
 * every wiring, every order of dropping our references, with or without a collection after each drop. An object we still hold stays
 * alive and nothing is left at the end; build with ASan and UBSan, which catch reads after free and double frees. (CBMC could not
 * finish this: the collector's growing work lists make the formula explode.) Run by tools/safety.sh rc. */
#include "rt.h"
#include <assert.h>

#define NODES 3

typedef struct { tx_obj h; void *a, *b; } node;

/* what the compiler generates for a type that can be part of a cycle */
static void drop_node(void *p) {
  node *n = (node *)p;
  if (tx_trace) { tx_trace(n->a); tx_trace(n->b); return; }
  tx_release_c_(n->a);
  tx_release_c_(n->b);
}

int main(void) {
  static const int order[6][3] = { {0,1,2}, {0,2,1}, {1,0,2}, {1,2,0}, {2,0,1}, {2,1,0} };
  long cases = 0, wirings = 1;
  for (int i = 0; i < 2 * NODES; i++) wirings *= NODES + 1;
  for (long w = 0; w < wirings; w++)
    for (int o = 0; o < 6; o++)
      for (int collect = 0; collect < 1 << NODES; collect++) {
        node *n[NODES];
        long rest = w;
        for (int i = 0; i < NODES; i++) n[i] = (node *)tx_new_obj(sizeof(node), drop_node, "rc");
        for (int i = 0; i < 2 * NODES; i++, rest /= NODES + 1) {
          void *to = rest % (NODES + 1) == NODES ? NULL : tx_retain_(n[rest % (NODES + 1)]);
          if (i % 2) n[i / 2]->b = to; else n[i / 2]->a = to;
        }
        for (int step = 0; step < NODES; step++) {
          tx_release_c_(n[order[o][step]]);
          if (collect >> step & 1) tx_collect();
          for (int later = step + 1; later < NODES; later++) assert(n[order[o][later]]->h.rc > 0);
        }
        tx_collect();
        assert(tx_live == 0);
        cases++;
      }
  printf("ok: %ld cases\n", cases);
  return 0;
}
