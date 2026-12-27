#!/usr/bin/env python3
"""Random programs that alias memory and change it under their own feet: elements lent to `var` and `ref` parameters while the callee
grows or shrinks the array, globals replaced while an object in them is in use, object cycles, closures that write what they captured.

Every program runs interpreted, compiled at -O1 and -O3, and under `--safe` (IR rules, leak check, ASan, UBSan). All must agree on
stdout and exit status; a panic is a fine result when they all give it. A program that fails is kept in build/fuzz/.
Usage: tests/fuzz_programs.py [N] [SEED]"""
import os, random, subprocess, sys

N = int(sys.argv[1]) if len(sys.argv) > 1 else 20
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
texel = os.path.join(root, "build", "texelc")
out_dir = os.path.join(root, "build", "fuzz")
MODES = [["--interp"], [], ["-O", "3"], ["--safe"]]

HEAD = """struct P
  n: int
  s: str
  xs: array[int]

  fn bump(var self, k: int)
    grow(k)
    self.n += k
    self.s += "m"

class C
  n: int = 0
  xs: array[int] = [1, 2]
  next: C? = NULL

var G: C = C.new()
var AI: array[int] = [1]
var AS: array[str] = ["a"]
var AP: array[P] = []
var AC: array[C] = []

fn grow(k: int)
  for i in 0..k
    AI.push(i)
    AS.push("s#{i}")
    AP.push(P(n: i, s: "p#{i}", xs: [i]))
    AC.push(C.new(n: i))

fn shrink()
  if AI.len > 1
    let _ = AI.pop()
  if AS.len > 1
    let _ = AS.pop()
  if AP.len > 1
    let _ = AP.pop()
  if AC.len > 1
    let _ = AC.pop()

fn replace(k: int): int
  G = C.new(n: k)
  AI = [k]
  AS = ["r#{k}"]
  AP = [P(n: k, s: "q", xs: [])]
  AC = [C.new(n: k)]
  return k

"""

# (type, places of that type: each is valid whenever the arrays are not empty, which HEAD's functions keep true once main has filled them)
PLACES = {
    "int": ["AI[{i}]", "AP[{i}].n", "AP[{i}].xs[0]", "G.n", "G.xs[0]", "AC[{i}].n", "AC[{i}].xs[1]", "AI[(AI[0] as% usize) % AI.len]"],
    "str": ["AS[{i}]", "AP[{i}].s"],
    "P": ["AP[{i}]"],
    "C": ["AC[{i}]"],
    "array[int]": ["AP[{i}].xs", "G.xs", "AC[{i}].xs"],
}
USE = {"int": '"#{x}"', "str": "x", "P": '"#{x.n} #{x.s}"', "C": '"#{x.n} #{x.xs.len}"', "array[int]": '"#{x.len}"'}
CHANGE = {"int": "x += 3", "str": 'x += "!"', "P": 'x = P(n: x.n + 1, s: x.s + "c", xs: [x.n])',
          "C": "x = C.new(n: x.n + 1)", "array[int]": "x.push(7)"}

def disturb(r):
    return r.choice(["grow({})".format(r.randint(1, 40)), "shrink()", "let _ = replace({})".format(r.randint(0, 9)), "print(\"-\")"])

def index(r):
    return r.choice(["0", "1 % AI.len" if r.random() < 0.3 else "0", "AI.len - 1"])

def place(r, t):
    p = r.choice(PLACES[t])
    arr = p.split("[")[0].split(".")[0]
    i = index(r).replace("AI", arr) if arr != "G" else "0"
    return p.replace("{i}", i)

def program(seed):
    r = random.Random(seed)
    fns, body = [], ["  grow({})".format(r.randint(1, 5))]
    for k in range(14):
        t = r.choice(list(PLACES))
        mode = r.choice(["var", "ref", "val"])
        param = {"var": "var x: ", "ref": "ref x: ", "val": "x: "}[mode] + t
        lines = ["fn f{}({})".format(k, param), "  " + disturb(r)]
        if mode == "var":
            lines.append("  " + CHANGE[t])
        if r.random() < 0.4:
            lines.append("  " + disturb(r))
        lines.append("  print({})".format(USE[t]))
        fns.append("\n".join(lines) + "\n")
        body.append("  grow(1)")
        kind = r.random()
        if kind < 0.7:
            body.append("  f{}({})".format(k, place(r, t)))
        elif kind < 0.8:
            body.append("  AP[0].bump({})".format(r.randint(1, 30)))
        elif kind < 0.9:
            body.append("  AI[0] += replace({})".format(r.randint(0, 9)) if r.random() < 0.5 else "  AS[0] += \"#{replace(2)}\"")
        else:
            body.append("  if AC.len > 1\n    AC[0].next = AC[1]\n    AC[1].next = AC[0]\n  " + disturb(r))
        body.append('  print("#{AI.len} #{AS[0]} #{G.n}")')
    return HEAD + "\n".join(fns) + "\nfn main()\n" + "\n".join(body) + "\n"

def run(mode, path):
    try:
        p = subprocess.run([texel, "run", *mode, path], capture_output=True, text=True, timeout=120, errors="replace")
    except subprocess.TimeoutExpired:
        return ("timeout", "", "")
    return (p.returncode, p.stdout, p.stderr)

os.makedirs(out_dir, exist_ok=True)
bad = 0
for n in range(N):
    seed = SEED * 100000 + n
    path = os.path.join(out_dir, "p%d.texel" % seed)
    with open(path, "w") as f:
        f.write(program(seed))
    results = [run(m, path) for m in MODES]
    want = results[0][:2]
    wrong = [(m, x) for m, x in zip(MODES, results) if x[:2] != want or x[0] not in (0, 101) or "internal error" in x[2] + x[1]]
    if wrong:
        bad += 1
        m, x = wrong[0]
        print("FAIL %s %s: exit %s, interpreter exit %s\n%s" % (path, " ".join(m) or "-O1", x[0], want[0], (x[2] or x[1])[:600]))
        if bad >= 3:
            break
    else:
        os.remove(path)
print("fuzz_programs: %d program(s), %d failed, seed %d" % (N if bad < 3 else n + 1, bad, SEED))
sys.exit(1 if bad else 0)
