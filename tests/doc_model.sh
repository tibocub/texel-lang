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
python3 -I tests/doc_repl.py || exit 1
for f in std/markdown.texel std/doc.texel std/terminal.texel std/markdown/man.texel; do ./build/texelc doc $f > /dev/null || { echo "doc model: texelc doc failed on $f"; exit 1; }; done
echo "doc model: std files read"
