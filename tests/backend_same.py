"""The C the texel backend (selfhost/backend_c.texel) writes must equal, byte for byte, the C `texel emit-c` writes (compiler/backend_c.nim),
for every program the texel front end accepts. Programs it does not support yet are counted, not compared."""
import subprocess, sys, glob, difflib

files = sorted(glob.glob("docs/examples/*.texel") + glob.glob("tests/programs/*.texel") + glob.glob("selfhost/*.texel") + [f for f in glob.glob("std/*.texel") if f not in ("std/thread.texel", "std/gc.texel", "std/path.texel", "std/fs.texel")])   # std/thread uses what only texelc has
if len(sys.argv) > 1:
    files = sys.argv[1:]
known = {l.split("#")[0].split()[0] for l in open("tests/same_exceptions.txt") if l.split("#")[0].strip()}   # fixed in selfhost/ only, so they differ from the Nim compiler on purpose
same = skipped = bad = 0
for f in files:
    if f in known:
        continue
    want = subprocess.run(["./build/texel", "emit-c", f], capture_output=True, text=True)
    if want.returncode != 0:
        continue                     # a program the Nim compiler rejects: error tests are not compared here
    got = subprocess.run(["./build/ccdump", f], capture_output=True, text=True).stdout
    if got.startswith("UNSUPPORTED"):
        skipped += 1
        continue
    if got.startswith("ERROR"):
        bad += 1
        print("REJECTED:", f, got.strip()[:150])
        continue
    if got.rstrip("\n") != want.stdout.rstrip("\n"):
        bad += 1
        print("DIFFERENT:", f)
        d = list(difflib.unified_diff(want.stdout.rstrip("\n").split("\n"), got.rstrip("\n").split("\n"), "nim", "texel", lineterm="", n=0))
        print("\n".join(d[:10]))
        continue
    same += 1
print(f"backend same: {same} programs equal, {skipped} not supported yet, {bad} differ")
sys.exit(1 if bad else 0)
