#!/usr/bin/env python3
"""A Windows build of tests/lsp_echo.texel (mingw, run under wine) must pass a message through byte for byte: the Windows C library turns
line ends into CR LF on output (and back on input) unless std/lsp sets binary mode, and the protocol counts bytes (tests/lsp.sh runs this
with TEXEL_WINDOWS=1)."""
import json, os, subprocess, sys, tempfile

texelc = sys.argv[1]
here = os.path.dirname(os.path.abspath(__file__))
tmp = tempfile.mkdtemp()
exe = os.path.join(tmp, "echo.exe")
r = subprocess.run([texelc, "build", "--target", "windows", os.path.join(here, "lsp_echo.texel"), "-o", exe], capture_output=True, text=True)
if r.returncode != 0:
    print("FAIL lsp (windows): the echo program did not build:", r.stderr[:300])
    sys.exit(1)
text = {"a": "line1\nline2 é😀", "b": [1, 2.5, None]}
body = json.dumps(text, ensure_ascii=False).encode("utf-8")
msg = b"Content-Length: %d\r\n\r\n" % len(body) + body
r = subprocess.run(["wine", exe], input=msg, capture_output=True, timeout=120)
head, _, rest = r.stdout.partition(b"\r\n\r\n")
ok = r.returncode == 0 and head == b"Content-Length: %d" % len(rest) and rest.count(b"\r\n") == 0 and json.loads(rest.decode("utf-8")) == text
print("lsp (windows): a message passes through standard input and output byte for byte", "ok" if ok else "FAILED")
sys.exit(0 if ok else 1)
