/* A plain-pointer front for Monocypher's Ed25519 check: the C importer does not read array-typed
   parameters (`const uint8_t sig[64]`) yet, so ed25519.texel calls this instead. */
#include <stddef.h>
#include <stdint.h>
/* Both sources define a `static hash_reduce` and the importer puts them in one translation unit: rename one. */
#define hash_reduce mono_hash_reduce
#include "monocypher.c"
#undef hash_reduce
#undef FOR
#define hash_reduce ed_hash_reduce
#include "monocypher-ed25519.c"
#undef hash_reduce

int txpm_ed25519_check(const uint8_t *sig, const uint8_t *pubkey, const uint8_t *msg, size_t len)
{
    return crypto_ed25519_check(sig, pubkey, msg, len);
}
