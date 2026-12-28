#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <cjson/cJSON.h>
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 100;
  size_t cap = (size_t)n * 64 + 16, len = 0;
  char *text = malloc(cap);
  text[len++] = '[';
  for (int i = 0; i < n; i++)
    len += (size_t)snprintf(text + len, cap - len, "%s{\"id\":%d,\"name\":\"item %d\",\"score\":%d}", i ? "," : "", i, i, i % 100);
  text[len++] = ']';
  text[len] = 0;
  cJSON *doc = cJSON_Parse(text), *item;
  long long sum = 0;
  cJSON_ArrayForEach(item, doc) sum += (long long)cJSON_GetObjectItemCaseSensitive(item, "score")->valuedouble;
  char *out = cJSON_PrintUnformatted(doc);
  printf("%lld %zu\n", sum, strlen(out));
  cJSON_free(out);
  cJSON_Delete(doc);
  free(text);
  return 0;
}
