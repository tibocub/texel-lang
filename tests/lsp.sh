#!/bin/sh
# `texelc lsp`, driven like an editor: by tests/lsp_test.py (a script that only speaks the protocol), by tests/lsp_fuzz.py (malformed and hostile
# messages), and by Neovim, a real client, when it is installed
cd "$(dirname "$0")/.." || exit 1
T="${TEXELC:-$PWD/build/texelc}"
python3 -I tests/lsp_test.py "$T" || exit 1
python3 -I tests/lsp_fuzz.py "$T" || exit 1
if [ -n "$TEXEL_WINDOWS" ] && command -v wine > /dev/null 2>&1; then python3 -I tests/lsp_win.py "$T" || exit 1; fi
if command -v nvim > /dev/null 2>&1; then
  D=$(mktemp -d) && cp -r tests/lsp "$D/proj" || exit 1
  nvim --headless -u NONE -l tests/lsp_nvim.lua "$T" "$D/proj" 2>&1
  rc=$?
  rm -rf "$D"
  exit $rc
fi
echo "lsp: nvim is not installed: the real-client check was skipped"
