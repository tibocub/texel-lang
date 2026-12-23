/* A C struct with array members, for tests/programs/c_struct_arrays.texel. */
#include <stdint.h>
#include <string.h>

struct rec { int32_t id; char name[12]; int16_t tags[3]; double w; };

void rec_fill(struct rec *r, int32_t id, const char *name) {
  memset(r, 0, sizeof *r);
  r->id = id;
  strncpy(r->name, name, sizeof r->name - 1);
  r->tags[0] = (int16_t)(id + 1); r->tags[1] = (int16_t)(id + 2); r->tags[2] = (int16_t)(id + 3);
  r->w = id * 0.5;
}

/* by value in and out: the interpreter has to describe the array members to libffi */
struct rec rec_make(int32_t id, const char *name) { struct rec r; rec_fill(&r, id, name); return r; }
int32_t rec_sum(struct rec r) { return r.id + r.tags[0] + r.tags[1] + r.tags[2] + (int32_t)strlen(r.name); }
