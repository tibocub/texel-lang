#!/bin/sh
# `texelc doc` on the example module of docs/doc_example gives the model in docs/doc_example/expected/geometry.json: the same JSON value (the file is laid out by hand, so
# it is compared as data, not as text). Also run on its own source: every doc comment of std/ must be found (a module doc and no crash).
cd docs/doc_example || exit 1
../../build/texelc doc geometry.texel > ../../build/doc_model.json || exit 1
cd ../..
python3 -I - <<'PYEOF' || exit 1
import json, sys
a = json.load(open('build/doc_model.json'))
b = json.load(open('docs/doc_example/expected/geometry.json'))
bad = []
def diff(x, y, path=''):
    if type(x) != type(y):
        bad.append(f'{path}: {x!r:.60} != {y!r:.60}')
    elif isinstance(x, dict):
        for k in sorted(set(x) | set(y)):
            if k not in x: bad.append(f'{path}/{k}: missing')
            elif k not in y: bad.append(f'{path}/{k}: unexpected')
            else: diff(x[k], y[k], f'{path}/{k}')
    elif isinstance(x, list):
        if len(x) != len(y): bad.append(f'{path}: {len(x)} items, expected {len(y)}')
        for i, (p, q) in enumerate(zip(x, y)): diff(p, q, f'{path}[{i}]')
    elif x != y:
        bad.append(f'{path}: {x!r:.60} != {y!r:.60}')
diff(a, b)
for line in bad[:20]: print('doc model:', line)
print('doc model:', 'ok' if not bad else f'{len(bad)} differences')
sys.exit(1 if bad else 0)
PYEOF
# the Markdown page of the same module is the hand-written one, character for character
(cd docs/doc_example && ../../build/texelc doc --format md geometry.texel) > build/doc_page.md || exit 1
diff -u docs/doc_example/expected/geometry.md build/doc_page.md > build/doc_page.diff && echo "doc model: markdown page ok" || { head -30 build/doc_page.diff; exit 1; }
# the HTML page is the file in expected/ (generated, then read by hand: docs/DOCGEN.md), and its tags are balanced
(cd docs/doc_example && ../../build/texelc doc --format html geometry.texel) > build/doc_page.html || exit 1
diff -u docs/doc_example/expected/geometry.html build/doc_page.html > build/doc_page_html.diff && echo "doc model: html page ok" || { head -30 build/doc_page_html.diff; exit 1; }
python3 -I - build/doc_page.html <<'PYEOF2' || exit 1
import sys
from html.parser import HTMLParser
class P(HTMLParser):
    def __init__(s): super().__init__(); s.st=[]; s.err=[]
    def handle_starttag(s,t,a):
        if t not in ('meta','link','input','br','hr','img'): s.st.append(t)
    def handle_endtag(s,t):
        if s.st and s.st[-1]==t: s.st.pop()
        else: s.err.append((t,s.getpos()))
p=P(); p.feed(open(sys.argv[1],encoding='utf-8').read())
if p.err or p.st: print('doc model: html tags not balanced', p.err[:3], p.st); sys.exit(1)
print('doc model: html tags balanced')
PYEOF2
# the man page is the file in expected/, and groff reads it with every warning on and says nothing (skipped without groff)
(cd docs/doc_example && ../../build/texelc doc --format man geometry.texel) > build/doc_page.3texel || exit 1
diff -u docs/doc_example/expected/geometry.3texel build/doc_page.3texel > build/doc_page_man.diff && echo "doc model: man page ok" || { head -30 build/doc_page_man.diff; exit 1; }
if command -v groff >/dev/null 2>&1; then
  groff -Kutf8 -t -man -Tutf8 -ww -z build/doc_page.3texel > build/doc_page_man.log 2>&1 && [ ! -s build/doc_page_man.log ] && echo "doc model: man page reads cleanly" || { head -10 build/doc_page_man.log; exit 1; }
fi
# `-o DIR` writes the page and the stylesheet it asks for
rm -rf build/doc_site && (cd docs/doc_example && ../../build/texelc doc --format html -o ../../build/doc_site geometry.texel) || exit 1
cmp -s build/doc_site/geometry.html build/doc_page.html && grep -q ':root' build/doc_site/texel-doc.css && grep -q 'href="texel-doc.css"' build/doc_site/geometry.html && echo "doc model: html folder ok" || { echo "doc model: -o DIR did not write the page and the stylesheet"; exit 1; }
python3 -I tests/doc_repl.py || exit 1
for f in std/markdown.texel std/doc.texel std/terminal.texel std/markdown/man.texel; do ./build/texelc doc $f > /dev/null || { echo "doc model: texelc doc failed on $f"; exit 1; }; done
echo "doc model: std files read"
