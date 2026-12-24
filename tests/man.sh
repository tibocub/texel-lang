#!/bin/sh
# std/markdown/man on every CommonMark and GFM example at once, as one man page: groff must read it, with tbl, with every warning on, and say nothing.
# Skipped when groff or the spec files (tests/commonmark.sh downloads them) are missing.
command -v groff >/dev/null 2>&1 || { echo "man: no groff: skipped"; exit 0; }
[ -f build/commonmark-spec.json ] && [ -f build/gfm-spec.json ] || { echo "man: no spec files (run tests/commonmark.sh first): skipped"; exit 0; }
d=build/man
rm -rf $d && mkdir -p $d
{
  printf '.TH EXAMPLES 7 "2026-01-01" "texel" "test"\n'
  ./build/texelc run tests/render_all.texel build/commonmark-spec.json man || exit 1
  ./build/texelc run tests/render_all.texel build/gfm-spec.json man || exit 1
} > $d/all.7
groff -Kutf8 -t -man -Tutf8 -ww -z $d/all.7 > $d/all.log 2>&1
rc=$?
echo "man: rc=$rc, $(grep -c 'warning\|error' $d/all.log) messages"
[ $rc -eq 0 ] && [ ! -s $d/all.log ] || { head -20 $d/all.log; exit 1; }
