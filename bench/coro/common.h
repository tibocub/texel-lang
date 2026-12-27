#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static long rss_kb(void) { FILE *f = fopen("/proc/self/statm", "r"); long a = 0, r = 0; if (f) { if (fscanf(f, "%ld %ld", &a, &r) != 2) r = 0; fclose(f); } return r * (sysconf(_SC_PAGESIZE) / 1024); }
#define SWITCHES 5000000
#define CHURN 100000
#define PARKED 10000
/* a task that has used `d` bytes of stack and then waits */
__attribute__((noinline)) static void deep(int d, void (*wait)(void)) { volatile char pad[256]; pad[0] = 1; if (d > 256) deep(d - 256, wait); else wait(); pad[255] = pad[0]; }
static int depth;
#define REPORT(name) printf("%-22s switch %6.1f ns | create+run+free %7.0f ns | %d parked: %6.1f KB each (%d B of stack used)\n", name, sw, churn, PARKED, kb, depth)
