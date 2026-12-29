/* Both Monocypher sources in one file, for `import c`: the importer puts every imported C file into one translation unit, and each source
   has a `static hash_reduce` and a `FOR` macro of its own. This file is texel's, the others in this folder are Monocypher's, unchanged. */
#include <stddef.h>
#include <stdint.h>
#define hash_reduce mono_hash_reduce
#include "monocypher.c"
#undef hash_reduce
#undef FOR
#define hash_reduce ed_hash_reduce
#include "monocypher-ed25519.c"
#undef hash_reduce
