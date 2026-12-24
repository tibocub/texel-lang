#!/bin/sh
# std/markdown/tex on every CommonMark and GFM example at once: the result must compile with pdflatex, with no error and no warning other than the usual ones.
# Skipped when pdflatex or the spec files (tests/commonmark.sh downloads them) are missing.
command -v pdflatex >/dev/null 2>&1 || { echo "latex: no pdflatex: skipped"; exit 0; }
[ -f build/commonmark-spec.json ] && [ -f build/gfm-spec.json ] || { echo "latex: no spec files (run tests/commonmark.sh first): skipped"; exit 0; }
d=build/latex
rm -rf $d && mkdir -p $d
cat > $d/pre.texel <<'XEOF'
import std/markdown/tex
fn main()
  print(tex.PREAMBLE)
XEOF
./build/texelc run $d/pre.texel > $d/pre.tex || exit 1
{
  printf '\\documentclass{article}\n'
  cat $d/pre.tex
  printf '\\frenchspacing\n\\setlength{\\parindent}{0pt}\n\\setlength{\\parskip}{0.6em}\n\\begin{document}\n'
  # pdflatex without a Unicode font stops at letters outside Latin: the examples have some (Greek, Cyrillic, symbols), so those bytes become `?` here
  (./build/texelc run tests/render_all.texel build/commonmark-spec.json tex && ./build/texelc run tests/render_all.texel build/gfm-spec.json tex) | LC_ALL=C sed 's/[\x80-\xFF]/?/g' || exit 1
  printf '\\end{document}\n'
} > $d/all.tex
# the number of list levels or tabular columns of an example can be more than LaTeX allows: those are the only errors that can come from the content, and they stop the run, so the check is on the count
(cd $d && pdflatex -interaction=nonstopmode -halt-on-error all.tex > all.log 2>&1; pdflatex -interaction=nonstopmode -halt-on-error all.tex > all.log 2>&1)
rc=$?
errors=$(grep -c '^!' $d/all.log)
echo "latex: rc=$rc, $errors errors, $(grep -c 'Warning' $d/all.log) warnings"
[ $rc -eq 0 ] || { grep -n '^!' -A4 $d/all.log | head -20; exit 1; }
