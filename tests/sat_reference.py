#!/usr/bin/env python3
"""Check `+| -| *|` on every integer width against Python's big integers (the differential fuzzer only
compares the two backends with each other). Usage: tests/sat_reference.py"""
import os, subprocess, sys, tempfile
texel = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "texelc")
types = {"int8_t": (8, True), "int16_t": (16, True), "int32_t": (32, True), "int64_t": (64, True),
         "uint8_t": (8, False), "uint16_t": (16, False), "uint32_t": (32, False), "uint64_t": (64, False)}
lines, want = ["fn main()"], []
for t, (bits, signed) in types.items():
    lo, hi = (-(1 << (bits - 1)), (1 << (bits - 1)) - 1) if signed else (0, (1 << bits) - 1)
    vals = sorted({lo, lo + 1, -1 if signed else 0, 0, 1, 2, 7, hi // 2, hi // 2 + 1, hi - 1, hi})
    vals = [v for v in vals if lo <= v <= hi]
    def lit(v):
        return "(%d - 1)" % (v + 1) if signed and v == lo else str(v)
    for a in vals:
        for b in vals:
            for op, f in (("+|", lambda x, y: x + y), ("-|", lambda x, y: x - y), ("*|", lambda x, y: x * y)):
                n = len(want)
                lines.append('  let a%d: %s = %s' % (n, t, lit(a)))
                lines.append('  let b%d: %s = %s' % (n, t, lit(b)))
                lines.append('  print("#{a%d %s b%d}")' % (n, op, n))
                want.append(str(max(lo, min(hi, f(a, b)))))
with tempfile.TemporaryDirectory() as d:
    p = os.path.join(d, "sat.texel")
    open(p, "w").write("\n".join(lines) + "\n")
    modes = [[], ["--interp"]]
    if subprocess.run([texel, "jit-available"]).returncode == 0: modes.append(["--jit"])
    for mode in modes:
        out = subprocess.run([texel, "run"] + mode + [p], capture_output=True, text=True).stdout.split()
        bad = [(i, w, g) for i, (w, g) in enumerate(zip(want, out)) if w != g]
        if len(out) != len(want) or bad:
            print("saturating arithmetic differs from the reference (%s):" % (mode or "compiled"), bad[:5], len(out), len(want))
            sys.exit(1)
print("saturating arithmetic matches Python on %d cases in %d backends" % (len(want), len(modes)))
