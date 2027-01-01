/* load the library, call it from a thread, unload it, then let that thread end */
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <time.h>
static int32_t (*remember)(int32_t);
static _Atomic int used, unloaded;
static void nap(void) { struct timespec t = {0, 1000000}; nanosleep(&t, NULL); }
static void *caller(void *arg) {
  (void)arg;
  remember(500);
  used = 1;
  while (!unloaded) nap();
  return NULL;
}
int main(int argc, char **argv) {
  void *lib = argc > 1 ? dlopen(argv[1], RTLD_NOW) : NULL;
  if (!lib) return 2;
  *(void **)&remember = dlsym(lib, "remember");
  pthread_t t;
  if (!remember || pthread_create(&t, NULL, caller, NULL)) return 2;
  while (!used) nap();
  dlclose(lib);
  unloaded = 1;
  return pthread_join(t, NULL);
}
