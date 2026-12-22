#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
typedef struct Node { struct Node *left, *right; } Node;
static Node *build(int d) {
  Node *n = malloc(sizeof(Node));
  if (d == 0) { n->left = n->right = NULL; return n; }
  n->left = build(d - 1);
  n->right = build(d - 1);
  return n;
}
static int check(Node *n, int d) { return d == 0 ? 1 : 1 + check(n->left, d - 1) + check(n->right, d - 1); }
static void release(Node *n) { if (n->left) { release(n->left); release(n->right); } free(n); }
int main(int argc, char **argv) {
  int max_depth = argc > 1 ? atoi(argv[1]) : 10;
  int64_t total = 0;
  for (int d = 4; d <= max_depth; d += 4) {
    int iters = 1 << (max_depth - d + 4);
    for (int i = 0; i < iters; i++) { Node *t = build(d); total += check(t, d); release(t); }
  }
  Node *long_lived = build(max_depth);
  printf("%lld %d\n", (long long)total, check(long_lived, max_depth));
  release(long_lived);
  return 0;
}
