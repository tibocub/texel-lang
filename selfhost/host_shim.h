/* the strings are returned as `char *` because that is what texel's `c.char*` is */
/* What this binary was built for, from the C compiler's own predefined macros (the texel names for operating systems and CPUs: modules.texel's
   host_tags). The Nim compiler gets the same facts from hostOS and hostCPU. */
static inline char *tx_host_os(void) {
#if defined(__ANDROID__)
  return (char *)"android";
#elif defined(__EMSCRIPTEN__)
  return (char *)"wasm";
#elif defined(_WIN32)
  return (char *)"windows";
#elif defined(__APPLE__)
  return (char *)"macos";
#elif defined(__FreeBSD__)
  return (char *)"freebsd";
#elif defined(__OpenBSD__)
  return (char *)"openbsd";
#elif defined(__NetBSD__)
  return (char *)"netbsd";
#elif defined(__linux__)
  return (char *)"linux";
#else
  return (char *)"unknown";
#endif
}

/* 1 when this machine stores the high byte of a number first (PowerPC64, s390x, ...), as the C compiler reports it. */
static inline int tx_host_big_endian(void) {
#if defined(__BYTE_ORDER__) && defined(__ORDER_BIG_ENDIAN__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
  return 1;
#else
  return 0;
#endif
}

static inline char *tx_host_arch(void) {
#if defined(__x86_64__) || defined(_M_X64)
  return (char *)"x86_64";
#elif defined(__i386__) || defined(_M_IX86)
  return (char *)"x86";
#elif defined(__aarch64__) || defined(_M_ARM64)
  return (char *)"aarch64";
#elif defined(__arm__)
  return (char *)"arm";
#elif defined(__riscv) && __riscv_xlen == 64
  return (char *)"riscv64";
#else
  return (char *)"unknown";
#endif
}
