"""The IR the texel checker (selfhost/check.texel) produces must equal what compiler/check.nim produces, for every program
the texel checker accepts. `texel ir` also lists the prelude's functions; only the functions the texel dump has are compared."""
import subprocess, sys, glob, re, os

def blocks(text):
    out, cur = {}, None
    for line in text.split("\n"):
        if line.startswith("fn "):
            cur = line[3:].split("(")[0]
            out[cur] = [line]
        elif line.startswith(" ") and cur is not None:
            out[cur].append(line)
        else:
            cur = None
    return out

files = sorted(glob.glob("docs/examples/*.texel") + glob.glob("tests/programs/*.texel") + glob.glob("selfhost/*.texel") + [f for f in glob.glob("std/*.texel") if f not in ("std/thread.texel", "std/gc.texel", "std/path.texel", "std/fs.texel")])   # std/thread uses what only texelc has (threads tag, sendable_copy)
known = {l.split("#")[0].split()[0] for l in open("tests/same_exceptions.txt") if l.split("#")[0].strip()}   # fixed in selfhost/ only, so they differ from the Nim compiler on purpose
same = skipped = bad = 0
for f in files:
    if f in known:
        continue
    want = subprocess.run(["./build/texel", "ir", f], capture_output=True, text=True)
    if want.returncode != 0:
        continue                     # a program the Nim checker rejects: error tests are not compared here
    got = subprocess.run(["./build/checkdump", f], capture_output=True, text=True).stdout
    if got.startswith("UNSUPPORTED"):
        skipped += 1
        continue
    if got.startswith("ERROR"):
        bad += 1
        print("REJECTED:", f, got.strip()[:150])
        continue
    wb, gb = blocks(want.stdout), blocks(got)
    missing = [k for k in gb if k not in wb]
    if missing or any(wb[k] != gb[k] for k in gb):
        bad += 1
        print("DIFFERENT:", f)
        for k in gb:
            if k in wb and wb[k] != gb[k]:
                a, b = "\n".join(wb[k]), "\n".join(gb[k])
                import difflib
                print("\n".join(list(difflib.unified_diff(a.split("\n"), b.split("\n"), "nim", "texel", lineterm=""))[:12]))
                break
        continue
    same += 1
print(f"check same: {same} programs equal, {skipped} not supported yet, {bad} differ")
sys.exit(1 if bad else 0)
