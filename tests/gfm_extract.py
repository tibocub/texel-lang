# Writes build/gfm-spec.json: the examples of GitHub's tables, task list and strikethrough extensions, in the format of the CommonMark spec.json.
# They come from the `spec.txt` of github/cmark-gfm (text under CC BY-SA, so downloaded, not kept in this repository). The spec writes the HTML of a
# checkbox with its attributes sorted and without the closing slash (the examples are compared after normalisation there); what GitHub writes is
# `<input type="checkbox" disabled="" />`, and that is what this converts the expected text to.
import json, re, sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src, encoding='utf-8').read().split('\n')
want = ('Tables (extension)', 'Task list items (extension)', 'Strikethrough (extension)')
out, sec, i = [], '', 0
while i < len(lines):
    l = lines[i]
    if l.startswith('## '):
        sec = l[3:].strip()
    if re.match(r'^`{32} example', l):
        i += 1
        md = []
        while lines[i] != '.':
            md.append(lines[i]); i += 1
        i += 1
        html = []
        while not lines[i].startswith('`' * 32):
            html.append(lines[i]); i += 1
        if sec in want:
            h = ('\n'.join(html) + '\n' if html else '').replace('→', '\t')
            h = h.replace('<input checked="" disabled="" type="checkbox">', '<input type="checkbox" checked="" disabled="" />')
            h = h.replace('<input disabled="" type="checkbox">', '<input type="checkbox" disabled="" />')
            out.append({'markdown': '\n'.join(md).replace('→', '\t') + '\n', 'html': h, 'example': len(out) + 1, 'section': sec})
    i += 1
json.dump(out, open(dst, 'w'))
