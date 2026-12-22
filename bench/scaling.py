#!/usr/bin/env python3
"""Does any standard-library operation get slower faster than its input grows?

Runs each operation of bench/scaling.texel at a size N and at 4N (N doubles until the small run takes at least 30 ms, so the clock
is not the noise) and prints the exponent: time(4N) / time(N) = 4^e. About 1.0 is linear, 1.1 is n log n, 2.0 is a hidden quadratic.
Exit status 1 when any operation has an exponent above 1.5 (a quadratic always shows as 1.8 to 2.0).

  python3 bench/scaling.py            # all operations
  python3 bench/scaling.py join map_churn
"""
import math, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXE = os.path.join(ROOT, "build", "scaling")
LIMIT = 1.5
OPS = ["sb_add", "repeat", "join", "split", "replace", "count", "find_miss", "trim", "lower", "parse_int", "interp",
       "array_push_pop", "extend", "sort", "filter_fold", "map_int", "map_stride", "map_str", "map_churn", "map_iter",
       "list_drop", "float_repr"]
START = {"find_miss": 20000, "sort": 20000, "float_repr": 2000, "map_str": 20000, "map_int": 50000, "map_stride": 50000}
CAP = 4_000_000


def run(op, n):
    out = subprocess.run([EXE, op, str(n)], capture_output=True, text=True, timeout=300)
    if out.returncode != 0:
        raise SystemExit(f"{op} {n}: {out.stdout.strip()} {out.stderr.strip()}")
    ms, check = out.stdout.split()
    return int(ms), check


def main():
    if not os.path.exists(EXE):
        subprocess.run([os.path.join(ROOT, "build", "texelc"), "build", "-O", "2", os.path.join(ROOT, "bench", "scaling.texel"),
                        "-o", EXE], check=True)
    ops = sys.argv[1:] or OPS
    bad = []
    print(f"{'operation':16} {'N':>9} {'ms':>7} {'4N ms':>8}  exponent")
    for op in ops:
        n = START.get(op, 20000)
        ms, _ = run(op, n)
        while ms < 30 and n < CAP:
            n *= 2
            ms, _ = run(op, n)
        # best of two for the big run: it is the one a stray hiccup would spoil
        ms4 = min(run(op, n * 4)[0], run(op, n * 4)[0])
        e = math.log(max(ms4, 1) / max(ms, 1)) / math.log(4)
        flag = "  <-- grows faster than its input" if e > LIMIT else ""
        print(f"{op:16} {n:>9} {ms:>7} {ms4:>8}  {e:.2f}{flag}")
        if e > LIMIT:
            bad.append(op)
    if bad:
        print("\nnot linear:", ", ".join(bad))
        sys.exit(1)


main()
