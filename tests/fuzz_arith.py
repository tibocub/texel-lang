#!/usr/bin/env python3
"""Differential fuzzing of the two backends on integer and float arithmetic.

Writes N random programs (each a list of single operations on edge-biased values, printed one per line)
and runs every one with `texelc same`: compiled by C and run by the interpreter, which must agree on
stdout, exit status and the abort message. Usage: tests/fuzz_arith.py [N] [SEED]"""
import os, random, subprocess, sys, tempfile

N = int(sys.argv[1]) if len(sys.argv) > 1 else 20
SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
texel = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "texelc")
random.seed(SEED)

INTS = {"int8_t": (8, True), "int16_t": (16, True), "int32_t": (32, True), "int64_t": (64, True),
        "uint8_t": (8, False), "uint16_t": (16, False), "uint32_t": (32, False), "uint64_t": (64, False)}

def lit(t, v):
    bits, signed = INTS[t]
    if signed and v == -(1 << (bits - 1)):
        return "(%d - 1)" % (v + 1)          # the minimum has no literal of its own
    return str(v)

def value(t):
    bits, signed = INTS[t]
    lo, hi = (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) if signed else (0, (1 << bits) - 1)
    if random.random() < 0.2:                      # edges are interesting, but they abort most programs early
        return random.choice([lo, hi, hi - 1, lo + 1, random.randint(lo, hi)])
    return random.choice([0, 1, 2, 3, 7, 100 if hi >= 100 else 7, random.randint(-100, 100) if signed else random.randint(0, 100)])

def clamp(t, v):
    bits, signed = INTS[t]
    lo, hi = (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) if signed else (0, (1 << bits) - 1)
    return max(lo, min(hi, v))

OPS = ["+", "-", "*", "/", "%", "&", "|", "^", "+%", "-%", "*%", "+|", "-|", "*|", "<<", ">>", "==", "<", ">="]

def program():
    out = []
    for k in range(30):
        t = random.choice(list(INTS))
        a, b = value(t), value(t)
        op = random.choice(OPS)
        if op in ("<<", ">>"):
            b = random.randint(0, INTS[t][0] + 1)
            b = clamp(t, b)
        out.append('  let a%d: %s = %s' % (k, t, lit(t, a)))
        out.append('  let b%d: %s = %s' % (k, t, lit(t, b)))
        out.append('  print("%s %s %s: #{a%d %s b%d}")' % (t, op, k, k, op, k))
        kind = random.random()
        if kind < 0.25:
            u = random.choice(list(INTS))
            out.append('  print("%s as %s: #{a%d as %s}")' % (t, u, k, u))
        elif kind < 0.4:
            out.append('  print("neg %d: #{-a%d}")' % (k, k) if INTS[t][1] else '  print("not %d: #{~a%d}")' % (k, k))
        elif kind < 0.55:
            f = random.choice(["0.0", "1.5", "-1.5", "25.9", "30.7", "-12.2", "100.5", "-0.5", "127.9", "255.9", "3000000000.0", "9.3e18", "1e20"])
            u = random.choice(list(INTS))
            out.append('  let f%d: double = %s' % (k, f))
            out.append('  print("double as %s %d: #{f%d as %s}")' % (u, k, k, u))
        elif kind < 0.7:
            out.append('  print("float %d: #{(a%d as double) / 3.0:.4} #{(a%d as float) * 1.1f}")' % (k, k, k))
    return "fn main()\n" + "\n".join(out) + "\n"

bad = 0
with tempfile.TemporaryDirectory() as d:
    for i in range(N):
        path = os.path.join(d, "fuzz_%d_%d.texel" % (SEED, i))
        open(path, "w").write(program())
        r = subprocess.run([texel, "same", path], capture_output=True, text=True)
        if r.returncode != 0:
            bad += 1
            keep = "/tmp/texel_fuzz_fail_%d_%d.texel" % (SEED, i)
            open(keep, "w").write(open(path).read())
            print(r.stdout.strip(), "\n  program kept at", keep)
print("fuzz: %d programs, %d differ" % (N, bad))
sys.exit(1 if bad else 0)
