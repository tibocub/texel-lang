#!/usr/bin/env python3
"""Run the benchmark programs in several languages and compare them.

  python3 bench/run.py                    # every program, every implementation, native sizes
  python3 bench/run.py --small            # the small sizes (what the interpreter can finish)
  python3 bench/run.py --only fib,sort    # some programs
  python3 bench/run.py --impls c,texel    # some implementations
  python3 bench/run.py --write            # also write the table to bench/results.md
  python3 bench/run.py --resume           # reuse the measurements saved by an earlier (maybe stopped) run
  python3 bench/run.py --drop texel,nim   # forget the saved measurements of these implementations first

`texel-manual` is the same program in texel without its GC (NAME.manual.texel: alloc, free and raw pointers), and the
`std_*` programs do one job with a std module and with the C library (std_json needs cJSON; it is skipped without it).
A program is skipped for an implementation that has no source for it.

Every implementation of a program must print exactly what the C one prints at the same size, or the run stops:
a fast wrong answer is not a result. Times are the best of several runs of the whole process (wall clock),
so for `texel-jit` and `texel-interp` they include start-up and, for the jit, compiling the program.
"""
import argparse, json, os, platform, re, shutil, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROG = os.path.join(ROOT, "bench", "programs")
OUT = os.path.join(ROOT, "build", "bench")
TEXELC = os.path.join(ROOT, "build", "texelc")
CACHE = os.path.join(OUT, "cache.jsonl")  # one json line per measurement; the last line for a (program, impl, n) wins

# name: (size for compiled code, size the interpreter can finish in a few seconds)
SIZES = {
    "fib": (40, 30),
    "collatz": (1000000, 60000),
    "sieve": (20000000, 1000000),
    "matmul": (500, 100),
    "nbody": (3000000, 40000),
    "mandelbrot": (2000, 300),
    "fannkuch": (10, 9),
    "sort": (3000000, 150000),
    "binary_trees": (16, 12),
    "hashmap": (3000000, 100000),
    "strings": (3000000, 100000),
    "lexer": (1000000, 10000),
    "dispatch": (50000, 1000),
    "std_print": (1000000, 50000),
    "std_sqrt": (20000000, 1000000),
    "std_find": (20000, 100),
    "std_file": (20000, 1000),
    "std_json": (100000, 2000),
}

# name: (source extension, build command or None, run command; {exe} {src} {n} are filled in)
IMPLS = {
    "c": ("c", "gcc -std=c11 -O2 -o {exe} {src} -lm", "{exe} {n}"),
    "nim": ("nim", "nim c -d:release --hints:off --warnings:off --nimcache:{exe}.cache -o:{exe} {src}", "{exe} {n}"),
    "texel": ("texel", TEXELC + " build -O 2 {src} -o {exe}", "{exe} {n}"),
    "texel-manual": ("manual.texel", TEXELC + " build -O 2 {src} -o {exe}", "{exe} {n}"),
    "texel-jit": ("texel", None, TEXELC + " run --jit {src} {n}"),
    "texel-interp": ("texel", None, TEXELC + " run --interp {src} {n}"),
    "luajit": ("lua", None, "luajit {src} {n}"),
    "lua": ("lua", None, "lua {src} {n}"),
}
SLOW = {"texel-interp"}  # run only at the small size in --small, and never repeated beyond 2 runs


def sh(cmd, timeout=600):
    t0 = time.perf_counter()
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout, cwd=ROOT)
    return p, time.perf_counter() - t0


def cjson_flags():
    """How to compile against cJSON, from Homebrew or the system; None when its header is not there."""
    brew = subprocess.run("brew --prefix cjson", shell=True, capture_output=True, text=True).stdout.strip()
    for p in (brew, "/usr"):
        if p and os.path.exists(f"{p}/include/cjson/cJSON.h"):
            static = f"{p}/lib/libcjson.a"
            return f" -I{p}/include " + (static if os.path.exists(static) else "-lcjson")
    return None


def build(impl, name):
    ext, bcmd, _ = IMPLS[impl]
    src = os.path.join(PROG, f"{name}.{ext}")
    exe = os.path.join(OUT, impl, name)
    if bcmd is None:
        return src, None
    os.makedirs(os.path.dirname(exe), exist_ok=True)
    if os.path.exists(exe) and os.path.getmtime(exe) > max(os.path.getmtime(src), os.path.getmtime(TEXELC) if impl.startswith("texel") else 0):
        return src, exe
    flags = cjson_flags() if impl == "c" and name == "std_json" else ""
    p, secs = sh(bcmd.format(exe=exe, src=src) + flags)
    if p.returncode != 0:
        sys.exit(f"build failed: {impl} {name}\n{p.stdout}{p.stderr}")
    return src, exe


def run_once(impl, src, exe, n):
    cmd = IMPLS[impl][2].format(exe=exe, src=src, n=n)
    p, secs = sh("/usr/bin/time -f '__RSS %M' " + cmd, timeout=900)
    m = re.search(r"__RSS (\d+)", p.stderr)
    return p.stdout.strip(), secs, int(m.group(1)) if m else 0, p.returncode


def measure(impl, src, exe, n, repeat):
    best, rss, out = None, 0, None
    for i in range(repeat):
        out, secs, kb, rc = run_once(impl, src, exe, n)
        if rc != 0:
            return out, None, 0
        best = secs if best is None else min(best, secs)
        rss = max(rss, kb)
        if secs > 8:  # one slow run is enough
            break
    return out, best, rss


def fmt(x):
    return "-" if x is None else (f"{x:.2f}" if x < 100 else f"{x:.0f}")


def load_cache():
    cache = {}
    if os.path.exists(CACHE):
        for line in open(CACHE):
            e = json.loads(line)
            cache[(e["name"], e["impl"], e["n"])] = e
    return cache


def save_cache(cache):
    os.makedirs(OUT, exist_ok=True)
    with open(CACHE, "w") as f:
        for e in cache.values():
            f.write(json.dumps(e) + "\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", default="")
    ap.add_argument("--impls", default="")
    ap.add_argument("--small", action="store_true")
    ap.add_argument("--repeat", type=int, default=3)
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--drop", default="")
    ap.add_argument("--rebuild", action="store_true", help="build the texel programs again (the runtime or the compiler changed)")
    a = ap.parse_args()
    if a.rebuild:
        for d in ("texel", "texel-manual"):
            shutil.rmtree(os.path.join(OUT, d), ignore_errors=True)
    cache = load_cache() if (a.resume or a.drop) else {}
    for k in [k for k in cache if k[1] in a.drop.split(",")]:
        del cache[k]
    names = [n for n in SIZES if not a.only or n in a.only.split(",")]
    impls = [i for i in IMPLS if not a.impls or i in a.impls.split(",")]
    if a.small is False and not a.impls:
        impls = [i for i in impls if i not in SLOW]  # the interpreter does not finish the big sizes
    if "std_json" in names and cjson_flags() is None:
        print("skipping std_json: cJSON's header is not installed")
        names.remove("std_json")
    for t in ("gcc", "nim", "lua", "luajit"):
        if shutil.which(t) is None and any(IMPLS[i][2].startswith(t) or (IMPLS[i][1] or "").startswith(t) for i in impls):
            sys.exit(f"missing tool: {t}")
    rows = {}
    for name in names:
        n = SIZES[name][1 if a.small else 0]
        expected = None
        for impl in (["c"] + [i for i in impls if i != "c"]):
            if not os.path.exists(os.path.join(PROG, f"{name}.{IMPLS[impl][0]}")):
                continue
            hit = cache.get((name, impl, n))
            if hit:
                if impl == "c":
                    expected = hit["out"] or run_once("c", *build("c", name), n)[0]  # imported rows have no output saved
                rows.setdefault(name, {})[impl] = (hit["secs"], hit["rss"])
                print(f"{name:13} {impl:13} n={n:<9} {hit['secs']:8.3f}s {hit['rss'] / 1024:7.1f} MB  (saved)", flush=True)
                continue
            src, exe = build(impl, name)
            rep = 2 if impl in SLOW else a.repeat
            out, secs, rss = measure(impl, src, exe, n, rep)
            if expected is None and impl == "c":
                expected = out
            if secs is None or out != expected:
                sys.exit(f"WRONG OUTPUT {name} {impl} n={n}\n  expected: {expected!r}\n  got:      {out!r}")
            rows.setdefault(name, {})[impl] = (secs, rss)
            cache[(name, impl, n)] = {"name": name, "impl": impl, "n": n, "secs": secs, "rss": rss, "out": out}
            save_cache(cache)
            print(f"{name:13} {impl:13} n={n:<9} {secs:8.3f}s {rss / 1024:7.1f} MB", flush=True)
    shown = [i for i in impls if i in IMPLS]
    if "c" not in shown:
        shown.insert(0, "c")
    lines = []
    lines.append("| program | " + " | ".join(f"{i} s" for i in shown) + " | " + " | ".join(f"{i}/c" for i in shown if i != "c") + " |")
    lines.append("|---|" + "---:|" * (len(shown) + len(shown) - 1))
    for name in names:
        r = rows[name]
        c = r["c"][0]
        cells = [fmt(r[i][0]) if i in r else "-" for i in shown]
        ratios = [(f"{r[i][0] / c:.1f}x" if i in r else "-") for i in shown if i != "c"]
        lines.append(f"| {name} (n={SIZES[name][1 if a.small else 0]}) | " + " | ".join(cells) + " | " + " | ".join(ratios) + " |")
    mem = ["| program | " + " | ".join(f"{i} MB" for i in shown) + " |", "|---|" + "---:|" * len(shown)]
    for name in names:
        mem.append(f"| {name} | " + " | ".join(f"{rows[name][i][1] / 1024:.0f}" if i in rows[name] else "-" for i in shown) + " |")
    table = "\n".join(lines) + "\n\nPeak memory:\n\n" + "\n".join(mem)
    print("\n" + table)
    if a.write:
        cpu = next((l.split(":")[1].strip() for l in open("/proc/cpuinfo") if l.startswith("model name")), platform.processor())
        ver = lambda c: subprocess.run(c, shell=True, capture_output=True, text=True).stdout.strip().split("\n")[0]
        head = f"{'Small sizes' if a.small else 'Native sizes'}, best of {a.repeat}, {time.strftime('%Y-%m-%d')}, {cpu}, commit {ver(f'git -C {ROOT} describe --always --dirty')}\n" \
               f"gcc: {ver('gcc --version')}; nim: {ver('nim --version')}; {ver('lua -v')}; {ver('luajit -v')}\n"
        with open(os.path.join(ROOT, "bench", "results.md"), "a") as f:
            f.write("\n### " + head.split("\n")[0] + "\n\n" + head.split("\n")[1] + "\n\n" + table + "\n")


if __name__ == "__main__":
    main()
