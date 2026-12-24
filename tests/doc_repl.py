# The text of docs/doc_example/expected/repl.txt against `texelc doc --format text`: every `print(doc.gen(geo...))` of the transcript (without a `format:` argument) must give
# the lines that follow it. `python3 -I tests/doc_repl.py --update` writes what texelc gives into the transcript instead (after an intended change of layout).
import re, subprocess, sys
path = 'docs/doc_example/expected/repl.txt'
lines = open(path, encoding='utf-8').read().split('\n')
update = '--update' in sys.argv
cmd_re = re.compile(r'^texel> print\(doc\.gen\(geo(\.[\w.]+)?(, private: true)?\)\)')
out, bad, checked, i = [], 0, 0, 0
while i < len(lines):
    line = lines[i]
    out.append(line)
    i += 1
    m = cmd_re.match(line)
    if not m:
        continue
    j = i
    while j < len(lines) and not lines[j].startswith('texel>'):
        j += 1
    block = lines[i:j]
    while block and block[-1] == '':
        block.pop()
    if block and block[0].startswith('error:'):
        out.extend(lines[i:j])
        i = j
        continue
    item = 'geometry' + (m.group(1) or '')
    args = ['../../build/texelc', 'doc', '--format', 'text', '--item', item] + (['--all'] if m.group(2) else []) + ['geometry.texel']
    r = subprocess.run(args, cwd='docs/doc_example', capture_output=True, text=True)
    got = r.stdout.rstrip('\n').split('\n')
    checked += 1
    if got != block:
        bad += 1
        if not update:
            print(f'doc repl: {item}{" (private)" if m.group(2) else ""} differs')
            for a, b in zip(got + [''] * 99, block + [''] * 99):
                if a != b:
                    print('   got :', a)
                    print('   want:', b)
                    break
    if update:
        out.extend(got + [''])
    else:
        out.extend(lines[i:j])
    i = j
if update:
    open(path, 'w', encoding='utf-8').write('\n'.join(out))
    print(f'doc repl: updated {bad} of {checked} blocks')
else:
    print(f'doc repl: {checked - bad} of {checked} blocks match')
    sys.exit(1 if bad else 0)
