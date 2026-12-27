#!/bin/sh
# Task switching on other processors and systems: builds tests/texelc/tasks_reuse.texel with `zig cc`, runs what this machine can
# (QEMU for Linux on other processors, Wine for Windows) and only builds the rest. Needs zig; skips what has no runner.
# Usage: tools/check-arch.sh      (from the repository, after `make`)
T=${TEXELC:-build/texelc}
SRC=tests/texelc/tasks_reuse.texel
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0
for t in x86-linux-musl x86_64-linux-musl aarch64-linux-musl arm-linux-musleabihf thumb-linux-musleabihf riscv64-linux-musl \
         x86_64-windows-gnu x86-windows-gnu aarch64-windows-gnu aarch64-macos x86_64-macos; do
  printf '#!/bin/sh\nexec zig cc -target %s "$@"\n' "$t" > "$W/zig-cc-$t"; chmod +x "$W/zig-cc-$t"
  if ! "$T" build --cc "$W/zig-cc-$t" -O 2 $SRC -o "$W/$t" > "$W/log" 2>&1; then echo "$t: BUILD FAILED"; grep -m3 error "$W/log"; fail=1; continue; fi
  bin=$W/$t; [ -f "$bin.exe" ] && bin=$bin.exe
  case $t in
    x86*linux*) run= ;;
    aarch64-linux*) run=qemu-aarch64 ;;
    arm*|thumb*) run=qemu-arm ;;
    riscv64*) run=qemu-riscv64 ;;
    x86*windows*) run=wine; export WINEDEBUG=-all ;;
    *) echo "$t: builds (not run here)"; continue ;;
  esac
  if [ -n "$run" ] && ! command -v $run > /dev/null; then echo "$t: builds (no $run)"; continue; fi
  got=$($run "$bin" 2>&1 | tr -d '\r')
  if [ "$got" = 482500 ]; then echo "$t: ok"; else echo "$t: WRONG: $got"; fail=1; fi
done
exit $fail
