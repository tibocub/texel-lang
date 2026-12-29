import random, sys
r = random.Random(int(sys.argv[1]))
WORDS = ["alpha","beta","gamma","x1","json","logger","1.10","no","0123","yes","null","~","true","a-b","c_d","v2.0.1","sw4gm4n/logger >= 1.2","http://x.y/z","a#b","it's","a:b","50%","@home","key with space"]
def plain():
    w = r.choice(WORDS)
    # plain scalars that Psych/our reader both take as written
    if w.startswith(("@","%")): w = "q"+w
    return w
def quoted():
    s = r.choice(["", " lead", "trail ", "a: b", "# not a comment", "tab\there", "q\"uote", "back\\slash", "uni é", "line\nbreak", "- dash", "[x]", "{y}", "&a", "*b", "!c", "|", ">", "'single'"])
    if r.random() < 0.5:
        esc = s.replace("\\","\\\\").replace('"','\\"').replace("\n","\\n").replace("\t","\\t")
        return '"' + esc + '"', s
    if "\n" in s or "\t" in s or "\\" in s: 
        esc = s.replace("\\","\\\\").replace('"','\\"').replace("\n","\\n").replace("\t","\\t")
        return '"' + esc + '"', s
    return "'" + s.replace("'", "''") + "'", s
def scalar():
    k = r.random()
    if k < 0.6:
        w = plain()
        return w, w
    q, v = quoted()
    return q, v
def key():
    k = r.random()
    if k < 0.8: return r.choice(["name","version","kind","requires","native","a","b","c","logger","json","zlib","x","y","z","k1","k2","k3","k4"])
    return r.choice(['"quoted key"', "'single key'", '"a: b"'])
def comment(): return ("   # " + r.choice(["note","a: b","x # y"])) if r.random() < 0.15 else ""
def block(indent, depth, out, force=None):
    sp = " " * indent
    if depth > 3 or r.random() < 0.25: kind = "list" if r.random() < 0.5 else "map"
    kind = force or r.choice(["map","map","list"])
    n = r.randint(1, 4)
    used = set()
    for i in range(n):
        if kind == "map":
            k = key()
            while k in used: k = key()
            used.add(k)
            c = r.random()
            if c < 0.45 or depth >= 3:
                s, _ = scalar()
                out.append(f"{sp}{k}: {s}{comment()}")
            elif c < 0.6:
                items = [plain() for _ in range(r.randint(0, 3))]
                out.append(f"{sp}{k}: [{', '.join(items)}]{comment()}")
            elif c < 0.7:
                out.append(f"{sp}{k}:{comment()}")
            elif c < 0.8:
                out.append(f"{sp}{k}:")
                lst(indent, depth + 1, out)         # a list at the key's own indent
            else:
                out.append(f"{sp}{k}:{comment()}")
                block(indent + r.choice([1, 2, 4]), depth + 1, out)
        else:
            c = r.random()
            if c < 0.5 or depth >= 3:
                s, _ = scalar()
                out.append(f"{sp}- {s}{comment()}")
            elif c < 0.75:
                # a mapping item
                j = len(out)
                out.append(None)
                sub = []
                block(indent + 2, depth + 1, sub, 'map')
                sub[0] = sp + "- " + sub[0][indent + 2:]
                out[j:j+1] = sub
            else:
                items = [plain() for _ in range(r.randint(0, 3))]
                out.append(f"{sp}- [{', '.join(items)}]")
def lst(indent, depth, out):
    sp = " " * indent
    for i in range(r.randint(1, 3)):
        s, _ = scalar()
        out.append(f"{sp}- {s}")
out = []
if r.random() < 0.3: out.append("# a leading comment")
block(0, 0, out)
print("\n".join(out))
