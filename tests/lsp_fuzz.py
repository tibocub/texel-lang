"""Feeds `texelc lsp` malformed and hostile messages and checks that it stays up and still answers a request afterwards (tests/lsp.sh runs it)."""
import subprocess, json, os, sys, time, select
T = sys.argv[1] if len(sys.argv) > 1 else "build/texelc"
proj = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lsp")
main = proj + "/main.texel"
U = "file://" + main
text = open(main).read()
def start():
    p = subprocess.Popen([T, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
    return p
def frame(body):
    b = body if isinstance(body, bytes) else json.dumps(body).encode()
    return b"Content-Length: %d\r\n\r\n" % len(b) + b
def read_one(p, timeout=5):
    r, _, _ = select.select([p.stdout], [], [], timeout)
    if not r: return "TIMEOUT"
    n = None
    while True:
        l = p.stdout.readline()
        if not l: return None
        l = l.strip()
        if l == b"": break
        if l.lower().startswith(b"content-length:"): n = int(l.split(b":")[1])
    body = b""
    while len(body) < n:
        chunk = p.stdout.read(n - len(body))
        if not chunk: break
        body += chunk
    return json.loads(body)
def init(p):
    p.stdin.write(frame({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}})); p.stdin.flush()
    read_one(p)
bad = 0
def case(name, raw_msgs, expect_alive=True, expect_reply=None):
    global bad
    p = start(); init(p)
    for m in raw_msgs:
        p.stdin.write(m if isinstance(m, bytes) else frame(m))
    # a probe request after the abuse must still be answered
    p.stdin.write(frame({"jsonrpc":"2.0","id":99,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":U}}})); p.stdin.flush()
    got = []
    t0 = time.time()
    while time.time() - t0 < 6:
        m = read_one(p, 3)
        if m is None or m == "TIMEOUT": break
        got.append(m)
        if isinstance(m, dict) and m.get("id") == 99: break
    alive = p.poll() is None
    answered = any(isinstance(m, dict) and m.get("id") == 99 for m in got)
    ok = (alive and answered) if expect_alive else True
    if not ok:
        bad += 1
        print("FAIL lsp fuzz:", name, "alive" if alive else "DEAD(rc=%s)" % p.poll(), "answered" if answered else "no answer", [str(m)[:100] for m in got][:3], b"")
    else:
        print("lsp fuzz: %s ok" % name)
    try: p.kill()
    except Exception: pass
open_msg = {"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U,"languageId":"texel","version":1,"text":text}}}
case("invalid JSON body", [b"Content-Length: 5\r\n\r\n{nope"])
case("body is not an object", [frame(b"[1,2,3]"), frame(b"42"), frame(b'"str"')])
case("no method", [{"jsonrpc":"2.0","id":2}])
case("params is a string", [{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":"x"}])
case("params missing", [{"jsonrpc":"2.0","id":2,"method":"textDocument/hover"}])
case("textDocument is a number", [{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":5,"position":{"line":0,"character":0}}}])
case("position missing", [open_msg, {"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":U}}}])
case("position wrong type", [open_msg, {"jsonrpc":"2.0","id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":U},"position":{"line":"a","character":None}}}])
case("negative position", [open_msg, {"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":U},"position":{"line":-5,"character":-1}}}])
case("huge position", [open_msg, {"jsonrpc":"2.0","id":2,"method":"textDocument/completion","params":{"textDocument":{"uri":U},"position":{"line":999999,"character":999999}}}])
case("unopened file", [{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///nonexistent/zz.texel"},"position":{"line":0,"character":0}}}])
case("not a file uri", [{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"http://example.com/x"},"position":{"line":0,"character":0}}}])
case("empty uri and weird escapes", [{"jsonrpc":"2.0","id":2,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":""}}}, {"jsonrpc":"2.0","id":3,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"file:///a%zz%"}}}])
case("didOpen without text", [{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U}}}])
case("didChange without changes", [open_msg, {"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":U,"version":2},"contentChanges":[]}}])
case("didChange on unopened", [{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///tmp/never.texel","version":2},"contentChanges":[{"text":"fn main()\n  let x = 1\n"}]}}])
case("didClose on unopened", [{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///tmp/never.texel"}}}])
case("binary garbage in text", [{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U,"languageId":"texel","version":1,"text":"\u0000\u0001\ufffd\ud83d\ude00 fn \"unterminated\n  ((("}}}])
case("empty file", [{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U,"languageId":"texel","version":1,"text":""}}}, {"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":U},"position":{"line":0,"character":0}}}, {"jsonrpc":"2.0","id":3,"method":"textDocument/completion","params":{"textDocument":{"uri":U},"position":{"line":0,"character":0}}}])
case("deeply nested garbage text", [{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U,"languageId":"texel","version":1,"text":"fn main()\n  let x = " + "(" * 5000}}}])
case("a very long line", [{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":U,"languageId":"texel","version":1,"text":"fn main()\n  print(\"" + "x" * 200000 + "\")\n"}}}])
case("headers with extra fields and odd case", [b"content-type: application/vscode-jsonrpc; charset=utf-8\r\nCONTENT-LENGTH: " + str(len(json.dumps({"jsonrpc":"2.0","method":"initialized","params":{}}))).encode() + b"\r\n\r\n" + json.dumps({"jsonrpc":"2.0","method":"initialized","params":{}}).encode()])
case("cancel request and unknown notification", [{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":5}}, {"jsonrpc":"2.0","method":"workspace/didChangeConfiguration","params":{"settings":{}}}, {"jsonrpc":"2.0","method":"$/setTrace","params":{"value":"off"}}])
case("id types: string, null, float", [{"jsonrpc":"2.0","id":"abc","method":"nope"}, {"jsonrpc":"2.0","id":None,"method":"nope"}, {"jsonrpc":"2.0","id":1.5,"method":"nope"}])
case("a response from the client", [{"jsonrpc":"2.0","id":7,"result":None}, {"jsonrpc":"2.0","id":8,"error":{"code":1,"message":"x"}}])
case("a hundred rapid changes", [open_msg] + [{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":U,"version":i},"contentChanges":[{"text":text + "\n# %d\n" % i}]}} for i in range(2, 102)])
# closing stdin without exit: the server must end
p = start(); init(p); p.stdin.close()
try:
    rc = p.wait(timeout=10); print("lsp fuzz: stdin closed ends the server (status %s) ok" % rc)
except Exception:
    bad += 1; print("FAIL lsp fuzz: stdin closed, but the server is still running"); p.kill()
sys.exit(1 if bad else 0)
