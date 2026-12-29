import random, sys
r = random.Random(int(sys.argv[2]))
s = open(sys.argv[1], encoding='utf-8').read()
alpha = [":", "-", " ", "\n", "#", '"', "'", "[", "]", "{", "}", "&", "*", "!", "|", ">", ",", "\t", "x", "\\", "%", "@", "?", "<<", "---"]
for _ in range(r.randint(1, 4)):
    k = r.random()
    p = r.randint(0, max(0, len(s)))
    if k < 0.5: s = s[:p] + r.choice(alpha) + s[p:]
    elif k < 0.8: s = s[:p] + s[p+1:]
    else:
        q = min(len(s), p + r.randint(1, 6)); s = s[:p] + s[q:]
sys.stdout.write(s)
