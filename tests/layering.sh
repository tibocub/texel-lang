#!/bin/sh
# Enforce docs/ARCHITECTURE.md: the IR and the backends must not depend on the front end.
cd "$(dirname "$0")/.."
fail=0
imports() { sed -n 's/^import //p' "$1" | grep -v '^c ' | grep -v '^std/' ; }       # the texel modules a file imports (not std, not C headers)
for f in selfhost/ir.texel; do
  bad=$(imports $f | tr '\n' ' ')
  [ -n "$bad" ] && { echo "layering: $f imports $bad (the IR may import only std)"; fail=1; }
done
for f in selfhost/backend_c.texel selfhost/vm.texel selfhost/layout.texel selfhost/cycles.texel selfhost/opt.texel selfhost/verify.texel selfhost/tcc.texel; do
  bad=$(imports $f | grep -vx 'ir' | grep -vx 'diag' | grep -vx 'layout' | grep -vx 'cycles' | grep -vx 'tcc' | tr '\n' ' ')
  [ -n "$bad" ] && { echo "layering: $f imports $bad (a backend may import only ir, diag, layout, cycles, the JIT binding and std)"; fail=1; }
done
[ $fail = 0 ] && echo "layering ok"
exit $fail
