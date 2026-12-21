/* libclang plus two accessors texel cannot write itself: CXType and CXToken hold C arrays, so texel sees them as opaque
   structs (usable by value, fields hidden). Imported by selfhost/cimport.texel as the one `cl` namespace. */
#include <clang-c/Index.h>
static inline int tx_type_kind(CXType t) { return (int)t.kind; }
static inline CXToken tx_token_at(CXToken *toks, unsigned i) { return toks[i]; }
static inline CXType tx_null_type(void) { CXType t; t.kind = CXType_Invalid; t.data[0] = 0; t.data[1] = 0; return t; }
