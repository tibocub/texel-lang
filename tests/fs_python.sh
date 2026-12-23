#!/bin/bash
# std/fs against Python on a real tree: the same entries, in sorted order, with the same kind, size and modification time (to the nanosecond),
# including non-ASCII names, empty and larger files, links (not followed) and a directory several levels down.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
TEXELC=${TEXELC:-build/texelc}
mkdir -p "$T/tree/a/b/c" "$T/tree/日本" "$T/tree/empty dir"
printf 'x' > "$T/tree/a/one"
: > "$T/tree/a/b/empty"
head -c 100000 /dev/urandom > "$T/tree/a/b/c/blob"
printf 'é' > "$T/tree/日本/héllo.txt"
printf 'sp ace' > "$T/tree/with space"
ln -s a/one "$T/tree/link"
ln -s nothing "$T/tree/dangling"
python3 -I - "$T/tree" > "$T/py.out" <<'PY'
import os, sys, stat
root = sys.argv[1]
def kind(m):
    return 'l' if stat.S_ISLNK(m) else 'd' if stat.S_ISDIR(m) else 'f' if stat.S_ISREG(m) else 'o'
def walk(d, rel):
    for name in sorted(os.listdir(d), key=lambda n: n.encode()):
        full = os.path.join(d, name)
        shown = name if not rel else rel + '/' + name
        s = os.lstat(full)
        k = kind(s.st_mode)
        print(f"{shown} {k} {0 if k == 'd' else s.st_size} {s.st_mtime_ns}")
        if k == 'd':
            walk(full, shown)
walk(root, '')
PY
"$TEXELC" run tests/fs/dump.texel "$T/tree" > "$T/tx.out" 2>&1
if cmp -s "$T/py.out" "$T/tx.out"; then
  echo "fs vs python: $(wc -l < "$T/py.out") entries identical"
else
  echo "FAIL fs vs python"; diff "$T/py.out" "$T/tx.out" | head -10; exit 1
fi
