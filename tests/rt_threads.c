/* The runtime's per-thread state, tested without the compiler: four threads each build strings through the sink stack and drop long
 * chains of objects (the deferred-free queue), and must get the numbers a single thread gets, with nothing leaked and no race.
 * Build: cc -DTX_THREADS -Iruntime tests/rt_threads.c (tests/threads.sh does it with sanitizers, and with mingw under wine). */
#include "rt.h"

typedef struct node { tx_obj hdr; struct node *next; } node;
static void node_drop(void *p) { tx_release_(((node *)p)->next); }
static node *chain(int n) {
  node *head = NULL;
  for (int i = 0; i < n; i++) { node *x = (node *)tx_new_obj(sizeof(node), node_drop, "rt_threads.c"); x->next = head; head = x; }
  return head;
}
static long work(int id) {
  long total = 0;
  for (int i = 0; i < 20000; i++) {
    tx_sink_push();
    tx_write_i64(i); tx_put("-", 1); tx_write_i64(id);
    tx_str s = tx_sink_pop("rt_threads.c");
    total += (long)s.n;
    tx_release_str(s);
    if (i % 1000 == 0) tx_release_(chain(500));
  }
  return total;
}

#define NTHREADS 4
static long result[NTHREADS];

#ifdef _WIN32
static DWORD WINAPI run(LPVOID arg) { int id = (int)(size_t)arg; result[id] = work(id); return 0; }
#else
static void *run(void *arg) { int id = (int)(size_t)arg; result[id] = work(id); return NULL; }
#endif

int main(void) {
  long expect[NTHREADS];
  for (int i = 0; i < NTHREADS; i++) expect[i] = work(i);
#ifdef _WIN32
  HANDLE th[NTHREADS];
  for (int i = 0; i < NTHREADS; i++) th[i] = CreateThread(NULL, 0, run, (LPVOID)(size_t)i, 0, NULL);
  for (int i = 0; i < NTHREADS; i++) { WaitForSingleObject(th[i], INFINITE); CloseHandle(th[i]); }
#else
  pthread_t th[NTHREADS];
  for (int i = 0; i < NTHREADS; i++) pthread_create(&th[i], NULL, run, (void *)(size_t)i);
  for (int i = 0; i < NTHREADS; i++) pthread_join(th[i], NULL);
#endif
  for (int i = 0; i < NTHREADS; i++)
    if (result[i] != expect[i]) { printf("FAIL: thread %d got %ld, expected %ld\n", i, result[i], expect[i]); return 1; }
  if ((long)tx_live != 0) { printf("FAIL: %ld objects alive\n", (long)tx_live); return 1; }
  printf("ok: %d threads, %ld %ld %ld %ld\n", NTHREADS, result[0], result[1], result[2], result[3]);
  return 0;
}
