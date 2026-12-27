/* Proof, for every input, that the checked and saturating arithmetic of runtime/rt.h has no undefined behaviour and returns the
 * mathematical result whenever it returns. Run by tools/safety.sh cbmc, with and without -D TX_PORTABLE. */
#include "rt.h"
#include <assert.h>

int64_t nondet_i64(void);

int main(void) {
  int64_t a = nondet_i64(), b = nondet_i64();
  __int128 sum = (__int128)a + b, dif = (__int128)a - b;
  int64_t x = tx_sadd_i64(a, b, "p"), y = tx_ssub_i64(a, b, "p");
  assert(x == (sum > INT64_MAX ? INT64_MAX : sum < INT64_MIN ? INT64_MIN : (int64_t)sum));
  assert(y == (dif > INT64_MAX ? INT64_MAX : dif < INT64_MIN ? INT64_MIN : (int64_t)dif));
  size_t len = (size_t)nondet_i64();
  tx_arr_check(a, len, "p");                     /* stops the program unless the index is inside */
  assert(a >= 0 && (uint64_t)a < len);
  assert(tx_add_i64(a, b, "p") == sum);
  assert(tx_sub_i64(a, b, "p") == dif);
  return 0;
}
