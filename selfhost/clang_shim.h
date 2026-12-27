/* libclang, loaded when the first C header is imported (a program that imports none never needs it), plus three accessors texel cannot write
   itself: CXType and CXToken hold C arrays, so texel sees them as opaque structs (usable by value, fields hidden). Imported by
   selfhost/cimport.texel as the one `cl` namespace.

   The clang-c headers give the types. Each function texel calls has a `tx_` wrapper below that finds the real one with dlsym on first use,
   so nothing here is linked against libclang. */
#include <clang-c/Index.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline int tx_type_kind(CXType t) { return (int)t.kind; }
static inline CXToken tx_token_at(CXToken *toks, unsigned i) { return toks[i]; }
static inline CXType tx_null_type(void) { CXType t; t.kind = CXType_Invalid; t.data[0] = 0; t.data[1] = 0; return t; }

static void *tx_cl_lib;

/* 1 when libclang was found (and loads it on the first call) */
static inline int tx_cl_loaded(void) {
  static const char *names[] = {
    "libclang.so", "libclang.so.22.1", "libclang.so.22", "libclang.so.21.1", "libclang.so.21", "libclang.so.20.1", "libclang.so.20",
    "libclang.so.19.1", "libclang.so.19", "libclang.so.18.1", "libclang.so.18", "libclang.so.17", "libclang.so.16", "libclang.so.15",
    "libclang.so.14", "libclang.dylib", "/opt/homebrew/opt/llvm/lib/libclang.dylib", "/usr/local/opt/llvm/lib/libclang.dylib",
    "/Library/Developer/CommandLineTools/usr/lib/libclang.dylib", "libclang.dll",
    /* Debian and Ubuntu name it after the LLVM version */
    "libclang-22.so.22", "libclang-21.so.21", "libclang-20.so.20", "libclang-19.so.19", "libclang-18.so.18", "libclang-18.so.1", "libclang-17.so.17",
    "libclang-17.so.1", "libclang-16.so.1", "libclang-15.so.1", "libclang-14.so.1", "libclang-14.so.13", NULL };
  static int tried;
  if (!tried) {
    tried = 1;
    for (int i = 0; names[i] && !tx_cl_lib; i++) tx_cl_lib = dlopen(names[i], RTLD_NOW | RTLD_GLOBAL);
  }
  return tx_cl_lib != NULL;
}

static inline void tx_cl_bind(void *slot, size_t n, const char *name) {
  void *p;
  if (!tx_cl_loaded()) { fprintf(stderr, "texel: this program imports C, which needs libclang (install clang or libclang-dev): none was found\n"); exit(70); }
  p = dlsym(tx_cl_lib, name);                                  /* ISO C has no cast from an object pointer to a function pointer: copy the bits */
  if (!p) { fprintf(stderr, "texel: libclang has no %s\n", name); exit(70); }
  memcpy(slot, &p, n);
}

#define TXCL(ret, name, params, args) \
  static inline ret tx_##name params { static ret (*f) params; if (!f) tx_cl_bind(&f, sizeof f, #name); return f args; }
#define TXCLV(name, params, args) \
  static inline void tx_##name params { static void (*f) params; if (!f) tx_cl_bind(&f, sizeof f, #name); f args; }

TXCL(CXIndex, clang_createIndex, (int a, int b), (a, b))
TXCL(unsigned, clang_Cursor_isAnonymous, (CXCursor c), (c))
TXCL(unsigned, clang_Cursor_isBitField, (CXCursor c), (c))
TXCL(unsigned, clang_equalCursors, (CXCursor a, CXCursor b), (a, b))
TXCL(int, clang_getFieldDeclBitWidth, (CXCursor c), (c))
TXCL(long long, clang_Cursor_getOffsetOfField, (CXCursor c), (c))
TXCL(unsigned, clang_Cursor_isMacroFunctionLike, (CXCursor c), (c))
TXCLV(clang_disposeString, (CXString s), (s))
TXCLV(clang_disposeTokens, (CXTranslationUnit tu, CXToken *toks, unsigned n), (tu, toks, n))
TXCL(CXString, clang_formatDiagnostic, (CXDiagnostic d, unsigned opts), (d, opts))
TXCL(CXType, clang_getArgType, (CXType t, unsigned i), (t, i))
TXCL(CXType, clang_getCanonicalType, (CXType t), (t))
TXCL(const char *, clang_getCString, (CXString s), (s))
TXCL(CXString, clang_getClangVersion, (void), ())
TXCL(CXSourceRange, clang_getCursorExtent, (CXCursor c), (c))
TXCL(long long, clang_getArraySize, (CXType t), (t))
TXCL(CXType, clang_getArrayElementType, (CXType t), (t))
TXCL(enum CXCursorKind, clang_getCursorKind, (CXCursor c), (c))
TXCL(CXString, clang_getCursorSpelling, (CXCursor c), (c))
TXCL(CXType, clang_getCursorType, (CXCursor c), (c))
TXCL(CXDiagnostic, clang_getDiagnostic, (CXTranslationUnit tu, unsigned i), (tu, i))
TXCL(enum CXDiagnosticSeverity, clang_getDiagnosticSeverity, (CXDiagnostic d), (d))
TXCL(long long, clang_getEnumConstantDeclValue, (CXCursor c), (c))
TXCL(CXType, clang_getEnumDeclIntegerType, (CXCursor c), (c))
TXCL(CXCursor, clang_getNullCursor, (void), ())
TXCL(int, clang_getNumArgTypes, (CXType t), (t))
TXCL(unsigned, clang_getNumDiagnostics, (CXTranslationUnit tu), (tu))
TXCL(CXType, clang_getPointeeType, (CXType t), (t))
TXCL(CXType, clang_getResultType, (CXType t), (t))
TXCL(CXString, clang_getTokenSpelling, (CXTranslationUnit tu, CXToken t), (tu, t))
TXCL(CXCursor, clang_getTranslationUnitCursor, (CXTranslationUnit tu), (tu))
TXCL(CXCursor, clang_getTypeDeclaration, (CXType t), (t))
TXCL(CXType, clang_getTypedefDeclUnderlyingType, (CXCursor c), (c))
TXCL(CXString, clang_getTypeSpelling, (CXType t), (t))
TXCL(unsigned, clang_isFunctionTypeVariadic, (CXType t), (t))
TXCL(CXTranslationUnit, clang_parseTranslationUnit, (CXIndex idx, const char *file, const char *const *args, int nargs, struct CXUnsavedFile *unsaved, unsigned nunsaved, unsigned opts), (idx, file, args, nargs, unsaved, nunsaved, opts))
TXCLV(clang_tokenize, (CXTranslationUnit tu, CXSourceRange r, CXToken **toks, unsigned *n), (tu, r, toks, n))
TXCL(CXType, clang_Type_getNamedType, (CXType t), (t))
TXCL(long long, clang_Type_getSizeOf, (CXType t), (t))
TXCL(long long, clang_Type_getAlignOf, (CXType t), (t))
TXCL(long long, clang_Type_getOffsetOf, (CXType t, const char *name), (t, name))
TXCL(unsigned, clang_visitChildren, (CXCursor parent, CXCursorVisitor v, CXClientData data), (parent, v, data))
