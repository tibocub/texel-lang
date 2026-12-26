#!/usr/bin/env python3
"""The test programs on a real FreeBSD: built and run inside a virtual machine (qemu with KVM), by FreeBSD's own compiler and C library.

Opt in, slow (a few minutes plus the first download of the VM image, about 650 MB, kept in ~/.cache/texel-vm/freebsd and checked against FreeBSD's SHA256):
    tests/freebsd.sh [--limit N] [--only NAME ...] [--keep]

How: texelc compiles each program as usual, but with a "compiler" that only records the C file and its flags; the C files and runtime/rt.h go on an ISO,
the machine boots (the loader is told to use the serial console), mounts it, builds every program with `cc` and runs it, and prints the results on the
console, where they are compared with the `# expect:` lines of each program. Programs that import a C header are left out (their libraries are this
machine's), as are the ones that only make sense on another system. Needs qemu-system-x86_64, /dev/kvm, genisoimage, xz and zig (its FreeBSD headers are what `import c` reads)."""
import base64, hashlib, os, re, select, shlex, shutil, subprocess, sys, tempfile, time, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.expanduser("~/.cache/texel-vm/freebsd")
VERSION = "15.2-RELEASE"
BASE = f"https://download.freebsd.org/releases/VM-IMAGES/{VERSION}/amd64/Latest"
IMAGE = f"FreeBSD-{VERSION}-amd64-ufs.qcow2"


def need(cond, msg):
    if not cond:
        print("tests/freebsd.sh: " + msg)
        sys.exit(2)


def ensure_image():
    qcow = os.path.join(CACHE, IMAGE)
    if os.path.exists(qcow):
        return qcow
    os.makedirs(CACHE, exist_ok=True)
    xz = qcow + ".xz"
    sums = urllib.request.urlopen(BASE + "/CHECKSUM.SHA256", timeout=60).read().decode()
    want = [l.split("= ")[1].strip() for l in sums.splitlines() if l.startswith(f"SHA256 ({IMAGE}.xz)")]
    need(want, "no checksum for the image in " + BASE)
    if not os.path.exists(xz):
        print(f"downloading {IMAGE}.xz ...")
        urllib.request.urlretrieve(f"{BASE}/{IMAGE}.xz", xz)
    h = hashlib.sha256()
    with open(xz, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    need(h.hexdigest() == want[0], "the downloaded image does not match FreeBSD's checksum; delete " + xz)
    subprocess.run(["xz", "-dk", xz], check=True)
    return qcow


def one_space(text):
    """What follows `# expect:`: one space is the separator, any further spaces belong to the expected line."""
    return text[1:] if text.startswith(" ") else text


def programs(only):
    files = []
    for pat in ("tests/programs", "tests/texelc"):
        d = os.path.join(ROOT, pat)
        files += sorted(os.path.join(d, f) for f in os.listdir(d) if f.endswith(".texel"))
    out = []
    for path in files:
        name = os.path.basename(path)[:-6]
        if only and name not in only:
            continue
        src = open(path, encoding="utf-8").read()
        head = [l[1:].lstrip(" ").rstrip("\n") for l in src.splitlines() if l.startswith("#")]
        if any(l.startswith(("expect-error:", "interp-only:")) for l in head):
            continue
        if any(l.startswith("needs:") and "windows" in l for l in head):
            continue
        if '.h"' in src or '.c"' in src or "tests/" in src or "docs/" in src:
            continue
        spec = {
            "out": [one_space(l[len("expect:"):]) for l in head if l.startswith("expect:")],
            "exit": int(next((l[len("expect-exit:"):].strip() for l in head if l.startswith("expect-exit:")), "0")),
            "err": [l[len("expect-stderr:"):].strip() for l in head if l.startswith("expect-stderr:")],
            "flags": shlex.split(next((l[len("flags:"):] for l in head if l.startswith("flags:")), "")),
            "cerr": "",
        }
        out.append((name, path, spec))
    return out


CAPTURE = """#!/bin/sh
# stands in for the C compiler. Its name tells texelc the target (FreeBSD: the `freebsd` tag, and the C headers of `import c` are read for FreeBSD,
# so `O_EXCL` and friends have FreeBSD's values); asked to preprocess it is `zig cc`, which knows those headers. Otherwise it keeps the C file and
# the flags texelc would have used, and makes an empty output file.
for a in "$@"; do
  if [ "$a" = -E ]; then exec zig cc -target x86_64-freebsd "$@"; fi
done
out=; src=
for a in "$@"; do
  case "$a" in
    *.c) src="$a";;
  esac
done
prev=
for a in "$@"; do
  if [ "$prev" = -o ]; then out="$a"; fi
  prev="$a"
done
cp "$src" "$TX_CAPDIR/$TX_NAME.c"
printf '%s\\n' "$@" > "$TX_CAPDIR/$TX_NAME.args"
: > "$out"
"""

GUEST = """#!/bin/sh
cd /tmp
for n in $(cat /mnt/manifest); do
  flags=$(cat /mnt/$n.flags 2>/dev/null)
  if cc -std=c11 -O1 $flags -I/mnt /mnt/$n.c -o /tmp/p_$n -lm -pthread > /tmp/cc_$n.log 2>&1; then
    timeout 60 /tmp/p_$n > /tmp/out_$n 2> /tmp/err_$n < /dev/null
    rc=$?
    echo "@@@BEGIN $n rc=$rc"; b64encode -r x < /tmp/out_$n; echo "@@@ERR"; head -c 600 /tmp/err_$n | b64encode -r x; echo "@@@END"
  else
    echo "@@@BEGIN $n rc=build"; echo "@@@ERR"; head -c 800 /tmp/cc_$n.log | b64encode -r x; echo "@@@END"
  fi
done
echo "@@@DONE"
"""


def host_compile(progs, work):
    cap = os.path.join(work, "zig-cc-x86_64-freebsd")
    open(cap, "w").write(CAPTURE)
    os.chmod(cap, 0o755)
    capdir = os.path.join(work, "cap")
    os.makedirs(capdir)
    env = dict(os.environ, TX_CAPDIR=capdir, CCACHE_DISABLE="1")
    env.pop("TEXEL_STD", None)
    env.pop("TEXEL_RUNTIME", None)
    ok = []
    for name, path, spec in progs:
        env["TX_NAME"] = name
        r = subprocess.run([os.path.join(ROOT, "build/texelc"), "build", "--cc", cap] + spec["flags"] + [path, "-o", os.path.join(work, "dummy")],
                           cwd=ROOT, env=env, capture_output=True, text=True)
        if r.returncode != 0 or not os.path.exists(os.path.join(capdir, name + ".c")):
            print(f"  skipped {name}: texelc did not get as far as the C compiler: {r.stderr.strip()[:120]}")
            continue
        spec["cerr"] = r.stderr          # what the compiler said (a macro that prints at compile time)
        args = open(os.path.join(capdir, name + ".args")).read().split("\n")
        flags = [a for a in args if a.startswith("-D")]
        for i, a in enumerate(args):          # `-D X` as two words
            if a == "-D" and i + 1 < len(args):
                flags.append("-D" + args[i + 1])
        flags = [f for f in flags if f != "-D"]
        flags.append("-DTX_LEAKCHECK")
        flags = sorted(set(flags))
        open(os.path.join(capdir, name + ".flags"), "w").write(" ".join(flags) + "\n")
        ok.append((name, path, spec))
    return capdir, ok


def make_iso(capdir, progs, work):
    shutil.copy(os.path.join(ROOT, "runtime/rt.h"), capdir)
    open(os.path.join(capdir, "manifest"), "w").write("\n".join(n for n, _, _ in progs) + "\n")
    open(os.path.join(capdir, "run.sh"), "w").write(GUEST)
    iso = os.path.join(work, "payload.iso")
    subprocess.run(["genisoimage", "-quiet", "-R", "-J", "-V", "TEXEL", "-o", iso, capdir], check=True)
    return iso


class Console:
    def __init__(self, cmd):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.buf = ""
        self.pos = 0

    def pump(self, timeout):
        r, _, _ = select.select([self.p.stdout], [], [], timeout)
        if r:
            data = os.read(self.p.stdout.fileno(), 65536)
            if not data:
                return False
            self.buf += data.decode("utf-8", "replace").replace("\r", "")
        return True

    def wait(self, pattern, timeout, why):
        """Wait until `pattern` (a regex) appears after the last match; returns the match."""
        end = time.time() + timeout
        rx = re.compile(pattern)
        while time.time() < end:
            m = rx.search(self.buf, self.pos)
            if m:
                self.pos = m.end()
                return m
            if not self.pump(1.0) and self.p.poll() is not None:
                break
        raise RuntimeError(f"timed out waiting for {why}; the console ended with:\n{self.buf[-800:]}")

    def send(self, text):
        self.p.stdin.write(text.encode())
        self.p.stdin.flush()


def run_vm(qcow, iso, work, log):
    overlay = os.path.join(work, "overlay.qcow2")
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-b", qcow, "-F", "qcow2", overlay], check=True)
    cmd = ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-m", "2048", "-smp", "2", "-nographic", "-serial", "mon:stdio",
           "-drive", f"file={overlay},if=virtio,format=qcow2", "-drive", f"file={iso},media=cdrom,if=ide,readonly=on",
           "-nic", "user,model=virtio-net-pci"]
    con = Console(cmd)
    try:
        # the loader: stop the countdown, go to its prompt, and ask for the serial console (the kernel writes to the screen otherwise)
        con.wait(r"Autoboot in \d+ seconds", 180, "the FreeBSD loader")
        con.send(" ")                          # stops the countdown; the menu is already drawn
        time.sleep(2)
        con.send("3")                          # "Escape to loader prompt"
        con.wait(r"OK ", 30, "the loader prompt")
        for line in ("set boot_serial=YES", "set console=comconsole", "boot"):
            for ch in line:                    # the loader reads the serial line slowly: one character at a time
                con.send(ch)
                time.sleep(0.05)
            con.send("\n")
            if line != "boot":
                con.wait(r"OK ", 60, "the loader prompt again")
        con.wait(r"login: ", 400, "the login prompt")
        con.send("root\n")
        m = con.wait(r"Password:|# ", 60, "the shell")
        if m.group(0) == "Password:":
            con.send("\n")
            con.wait(r"# ", 60, "the shell")
        con.send("sh\n")
        con.send("PS1='READY# '; echo started-up\n")
        con.wait(r"READY# ", 30, "a shell")
        con.send("mount_cd9660 /dev/cd0 /mnt && sh /mnt/run.sh\n")
        con.wait(r"@@@DONE", 3600, "the end of the run")
        text = con.buf
        con.send("poweroff\n")
        try:
            con.p.wait(timeout=60)
        except subprocess.TimeoutExpired:
            pass
        return text
    finally:
        open(log, "w").write(con.buf)
        if con.p.poll() is None:
            con.p.kill()


def compare(progs, text):
    got = {}
    for m in re.finditer(r"@@@BEGIN (\S+) rc=(\S+)\n(.*?)@@@ERR\n(.*?)@@@END", text, re.S):
        name, rc, out, err = m.groups()
        out = base64.b64decode(out.replace("\n", "")).decode("utf-8", "replace") if rc != "build" else ""
        err = base64.b64decode(err.replace("\n", "")).decode("utf-8", "replace")
        got[name] = (rc, out.split("\n")[:-1] if out.endswith("\n") else (out.split("\n") if out else []), err)
    bad = 0
    for name, path, spec in progs:
        if name not in got:
            print(f"FAIL {name}: no result")
            bad += 1
            continue
        rc, out, err = got[name]
        why = []
        if rc == "build":
            why.append("did not build: " + err.strip()[:600])
        else:
            if out != spec["out"]:
                why.append(f"stdout differs\n  want: {spec['out']}\n  got:  {out}")
            if int(rc) != spec["exit"]:
                why.append(f"exit status want {spec['exit']}, got {rc}")
            for e in spec["err"]:
                if e not in err and e not in spec["cerr"]:
                    why.append(f'stderr lacks "{e}"; it is: {err.strip()[:300]}')
        if why:
            bad += 1
            print(f"FAIL {name} [FreeBSD {VERSION}]: " + "\n".join(why))
    print(f"{len(progs) - bad} of {len(progs)} programs pass on FreeBSD {VERSION}")
    return bad


def main():
    args = sys.argv[1:]
    only, limit, keep = [], 0, False
    i = 0
    while i < len(args):
        if args[i] == "--limit":
            limit = int(args[i + 1]); i += 1
        elif args[i] == "--only":
            while i + 1 < len(args) and not args[i + 1].startswith("--"):
                only.append(args[i + 1]); i += 1
        elif args[i] == "--keep":
            keep = True
        else:
            need(False, "usage: tests/freebsd.sh [--limit N] [--only NAME ...] [--keep]")
        i += 1
    for tool in ("qemu-system-x86_64", "qemu-img", "genisoimage", "xz", "zig"):
        need(shutil.which(tool), f"{tool} is needed")
    need(os.access("/dev/kvm", os.R_OK | os.W_OK), "/dev/kvm is not usable (the virtual machine would be far too slow)")
    need(os.path.exists(os.path.join(ROOT, "build/texelc")), "build/texelc is missing: run tests/run.sh or make first")
    qcow = ensure_image()
    progs = programs(only)
    if limit:
        progs = progs[:limit]
    work = tempfile.mkdtemp(prefix="texel-freebsd-")
    try:
        print(f"{len(progs)} programs, compiling to C ...")
        capdir, progs = host_compile(progs, work)
        iso = make_iso(capdir, progs, work)
        log = os.path.join(work, "console.log")
        print(f"booting FreeBSD {VERSION} (about a minute), then building and running {len(progs)} programs ...")
        text = run_vm(qcow, iso, work, log)
        bad = compare(progs, text)
        if keep or bad:
            print("console log kept in " + log)
            work = None
        sys.exit(1 if bad else 0)
    finally:
        if work:
            shutil.rmtree(work, ignore_errors=True)


main()
