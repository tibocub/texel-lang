#!/bin/sh
# Enforce docs/ARCHITECTURE.md: the IR and the backends must not depend on the front end.
cd "$(dirname "$0")/.."
fail=0
imports() { sed -n 's/^import //p' "$1" | sed 's|std/\[[^]]*\]||g; s|std/[a-z]*||g' | tr ', ' '\n\n' | grep -v '^$'; }
for f in compiler/ir.nim; do
  bad=$(imports $f | grep -v '^std' | tr '\n' ' ')
  [ -n "$bad" ] && { echo "layering: $f imports $bad (the IR may import only std)"; fail=1; }
done
for f in compiler/backend_*.nim compiler/interp.nim compiler/layout.nim; do
  bad=$(imports $f | grep -vx 'ir' | grep -vx 'diag' | grep -vx 'ffi' | grep -vx 'layout' | grep -v '^std' | tr '\n' ' ')
  [ -n "$bad" ] && { echo "layering: $f imports $bad (a backend may import only ir, diag, layout and the ffi bindings)"; fail=1; }
done
[ $fail = 0 ] && echo "layering ok"
exit $fail
