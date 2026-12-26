#!/usr/bin/env python3
"""Drives `texelc lsp` like an editor and checks what it answers (tests/lsp.sh runs it)."""
import json, os, subprocess, sys, tempfile, shutil

TEXELC = sys.argv[1] if len(sys.argv) > 1 else "build/texelc"
HERE = os.path.dirname(os.path.abspath(__file__))
failures = 0

def check(name, cond, detail=""):
    global failures
    if cond:
        print(f"lsp: {name} ok")
    else:
        failures += 1
        print(f"FAIL lsp: {name} {detail}")

class Client:
    def __init__(self, root):
        self.p = subprocess.Popen([TEXELC, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.n = 0
        self.notes = []
        self.root = root

    def send(self, msg):
        body = json.dumps(msg).encode("utf-8")
        self.p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(body) + body)
        self.p.stdin.flush()

    def read(self):
        length = None
        while True:
            line = self.p.stdout.readline()
            if not line:
                return None
            line = line.strip()
            if line == b"":
                break
            if line.lower().startswith(b"content-length:"):
                length = int(line.split(b":")[1])
        return json.loads(self.p.stdout.read(length))

    def request(self, method, params):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params})
        while True:
            m = self.read()
            if m is None:
                raise RuntimeError("server closed")
            if m.get("id") == self.n:
                return m
            self.notes.append(m)

    def notify(self, method, params):
        if method in ("textDocument/didOpen", "textDocument/didChange", "textDocument/didSave"):
            self.notes = [m for m in self.notes if m.get("method") != "textDocument/publishDiagnostics"]
        self.send({"jsonrpc": "2.0", "method": method, "params": params})

    def diagnostics(self, uri):
        """The latest publishDiagnostics for uri, waiting for one if none arrived yet."""
        while True:
            for m in reversed(self.notes):
                if m.get("method") == "textDocument/publishDiagnostics" and m["params"]["uri"] == uri:
                    self.notes.remove(m)
                    return m["params"]["diagnostics"]
            m = self.read()
            if m is None:
                raise RuntimeError("server closed")
            self.notes.append(m)

def uri(path):
    return "file://" + path

def pos(text, needle, nth=0, inside=0):
    """The LSP position (UTF-16) of the `inside`-th character of the `nth` occurrence of needle."""
    i = -1
    for _ in range(nth + 1):
        i = text.index(needle, i + 1)
    i += inside
    line = text.count("\n", 0, i)
    start = text.rfind("\n", 0, i) + 1
    col = len(text[start:i].encode("utf-16-le")) // 2
    return {"line": line, "character": col}

def main():
    tmp = tempfile.mkdtemp()
    shutil.copytree(os.path.join(HERE, "lsp"), os.path.join(tmp, "proj"))
    proj = os.path.join(tmp, "proj")
    main_path = os.path.join(proj, "main.texel")
    text = open(main_path, encoding="utf-8").read()
    u = uri(main_path)
    td = {"textDocument": {"uri": u}}
    c = Client(proj)

    r = c.request("initialize", {"capabilities": {}, "rootUri": uri(proj)})
    caps = r["result"]["capabilities"]
    check("initialize: capabilities", caps["hoverProvider"] and caps["definitionProvider"] and caps["documentSymbolProvider"] and caps["completionProvider"] and caps["signatureHelpProvider"] and caps["documentFormattingProvider"])
    check("initialize: UTF-16 by default", "positionEncoding" not in caps)
    c.notify("initialized", {})
    r = c.request("textDocument/hover", {**td, "position": {"line": 0, "character": 0}})
    check("request after initialize answers", "error" not in r)

    c.notify("textDocument/didOpen", {"textDocument": {"uri": u, "languageId": "texel", "version": 1, "text": text}})
    d = c.diagnostics(u)
    check("a correct file has no diagnostics", d == [], str(d))

    # hover: a top-level function with its doc, a method through a typed local, a field, a local, a module member
    r = c.request("textDocument/hover", {**td, "position": pos(text, "add(p.x", 0, 1)})
    v = r["result"]["contents"]["value"]
    check("hover on a function: signature and doc", "fn add(a: int, b: int): int" in v and "Adds two numbers." in v, v)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "total()", 0, 2)})
    v = r["result"]["contents"]["value"]
    check("hover on a method of a typed local", "fn total" in v and "The sum of both coordinates." in v, v)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "p.x", 0, 0)})
    v = r["result"]["contents"]["value"]
    check("hover on a local", "variable" in v and "p: Point" in v, v)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "area()", 0, 1)})
    v = r["result"]["contents"]["value"]
    check("hover on a method of a class from another module", "The area, roughly" in v, v)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "Circle.new", 0, 2)})
    v = r["result"]["contents"]["value"]
    check("hover on module.Type", "A circle." in v, v)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "\n\nfn main", 0, 2)})
    check("hover on nothing is null", r["result"] is None, str(r))

    # definition
    r = c.request("textDocument/definition", {**td, "position": pos(text, "add(p.x", 0, 1)})
    loc = r["result"][0]
    check("definition of a function", loc["uri"] == u and loc["range"]["start"] == pos(text, "fn add", 0, 3), str(loc))
    r = c.request("textDocument/definition", {**td, "position": pos(text, "p.x", 0, 0)})
    loc = r["result"]
    check("definition of a local", loc["uri"] == u and loc["range"]["start"] == pos(text, "let p", 0, 4), str(loc))
    r = c.request("textDocument/definition", {**td, "position": pos(text, "Circle.new", 0, 0)})
    check("definition of a module alias", r["result"] is not None and r["result"][0]["uri"].endswith("lib/shapes.texel"), str(r))
    r = c.request("textDocument/definition", {**td, "position": pos(text, "Circle.new", 0, 2)})
    check("definition of module.Type is in the other file", r["result"][0]["uri"].endswith("lib/shapes.texel") and r["result"][0]["range"]["start"]["line"] == 3, str(r))
    r = c.request("textDocument/definition", {**td, "position": pos(text, "self.x", 0, 0)})
    check("definition of self is the parameter", r["result"] is not None and r["result"]["uri"] == u, str(r))

    # symbols: nested
    r = c.request("textDocument/documentSymbol", td)
    names = [s["name"] for s in r["result"]]
    check("outline top level", names == ["add", "Point", "main"], str(names))
    point = [s for s in r["result"] if s["name"] == "Point"][0]
    check("outline children", [k["name"] for k in point["children"]] == ["x", "y", "total"], str(point["children"]))
    check("outline kinds", point["kind"] == 23 and point["children"][2]["kind"] == 6 and point["children"][0]["kind"] == 8)
    add = r["result"][0]
    check("outline selection range is the name", add["selectionRange"]["start"] == pos(text, "fn add", 0, 3), str(add))

    # completion
    r = c.request("textDocument/completion", {**td, "position": pos(text, "p.x, 3", 0, 2)})
    labels = [i["label"] for i in r["result"]]
    check("members of a typed local", set(labels) == {"x", "y", "total"}, str(labels))
    r = c.request("textDocument/completion", {**td, "position": pos(text, "shapes.Circle", 0, 7)})
    labels = [i["label"] for i in r["result"]]
    check("members of a module", "Circle" in labels and "SIDES" in labels, str(labels))
    r = c.request("textDocument/completion", {**td, "position": pos(text, "print(\"#{n}", 0, 0)})
    labels = [i["label"] for i in r["result"]]
    check("names in scope: locals, top level, modules, keywords", all(x in labels for x in ["p", "n", "add", "Point", "shapes", "let", "Option"]), str(labels[:12]))

    # signature help
    r = c.request("textDocument/signatureHelp", {**td, "position": pos(text, "p.x, 3", 0, 5)})
    s = r["result"]
    check("signature help marks the second parameter", s and s["activeParameter"] == 1 and [p["label"] for p in s["signatures"][0]["parameters"]] == ["a: int", "b: int"], str(s))

    # change: a type error shows as a diagnostic at the right place; fixing it clears it
    bad = text.replace("let n = add(p.x, 3)", "let n: str = add(p.x, 3)")
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 2}, "contentChanges": [{"text": bad}]})
    d = c.diagnostics(u)
    check("a type error is a diagnostic", len(d) == 1 and d[0]["severity"] == 1 and d[0]["source"] == "texel", str(d))
    check("the diagnostic points at the line", d and d[0]["range"]["start"]["line"] == bad.split("\n").index("  let n: str = add(p.x, 3)"), str(d))
    r = c.request("textDocument/hover", {**td, "position": pos(bad, "add(p.x", 0, 1)})
    check("hover still answers while the file does not check", r["result"] is not None and "fn add" in r["result"]["contents"]["value"])
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 3}, "contentChanges": [{"text": text}]})
    d = c.diagnostics(u)
    check("fixing it clears the diagnostic", d == [], str(d))
    r = c.request("textDocument/hover", {**td, "position": {"line": 0, "character": 0}})
    check("one change is one diagnostics message", not [m for m in c.notes if m.get("method") == "textDocument/publishDiagnostics"], str(c.notes))

    # an ignored result carries a code and an edit, offered back as a quick fix
    dropped = text + "\nfn one(): int = 1\n\nfn drops_it()\n  one()\n"
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 30}, "contentChanges": [{"text": dropped}]})
    d = c.diagnostics(u)
    check("an ignored result has its code", len(d) == 1 and d[0].get("code") == "ignored-result", str(d))
    r = c.request("textDocument/codeAction", {**td, "range": d[0]["range"], "context": {"diagnostics": d}})
    acts = r["result"]
    check("and a quick fix that writes `let _ =`", len(acts) == 1 and acts[0]["edit"]["changes"][u][0]["newText"] == "let _ = ", str(acts))
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 31}, "contentChanges": [{"text": text}]})
    c.diagnostics(u)

    # a warning has severity 2, its code, and a fix
    loose = text + "\nfn loose()\n  let idle = 1\n"
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 32}, "contentChanges": [{"text": loose}]})
    d = c.diagnostics(u)
    check("an unused variable is a warning", len(d) == 1 and d[0]["severity"] == 2 and d[0]["code"] == "unused-variable" and d[0]["data"][0]["newText"] == "_", str(d))
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 33}, "contentChanges": [{"text": text}]})
    check("and is cleared when gone", c.diagnostics(u) == [])

    # a syntax error, then positions after an emoji (UTF-16: the emoji is two units)
    broken = text.replace("return a + b", "return a +")
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 4}, "contentChanges": [{"text": broken}]})
    d = c.diagnostics(u)
    check("a syntax error is a diagnostic", len(d) == 1, str(d))
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 5}, "contentChanges": [{"text": text}]})
    c.diagnostics(u)
    r = c.request("textDocument/hover", {**td, "position": pos(text, "😀#{n}", 0, 3)})
    check("positions after an emoji line count UTF-16 units", r["result"] is not None and "variable" in r["result"]["contents"]["value"], str(r))

    # an error in another file is shown on that file
    other = os.path.join(proj, "lib", "shapes.texel")
    good = open(other, encoding="utf-8").read()
    open(other, "w", encoding="utf-8").write(good.replace("self.r * self.r * 3", "self.r * missing"))
    c.notify("textDocument/didSave", td)
    d = c.diagnostics(uri(other))
    check("an error in an imported file lands on that file", len(d) == 1 and "missing" in d[0]["message"], str(d))
    open(other, "w", encoding="utf-8").write(good)
    c.notify("textDocument/didSave", td)
    d = c.diagnostics(uri(other))
    check("and is cleared when fixed", d == [], str(d))

    # formatting: trailing spaces go
    messy = text.replace("return a + b", "return a + b   ")
    c.notify("textDocument/didChange", {"textDocument": {"uri": u, "version": 6}, "contentChanges": [{"text": messy}]})
    c.diagnostics(u)
    r = c.request("textDocument/formatting", {**td, "options": {"tabSize": 2, "insertSpaces": True}})
    check("formatting returns one whole-document edit", len(r["result"]) == 1 and r["result"][0]["newText"] == text, str(r)[:200])

    r = c.request("workspace/nothing", {})
    check("an unknown request is an error, not silence", r.get("error", {}).get("code") == -32601, str(r))

    # close clears; shutdown then exit gives status 0
    c.notify("textDocument/didClose", td)
    r = c.request("shutdown", None)
    check("shutdown answers null", r["result"] is None)
    c.notify("exit", None)
    code = c.p.wait(timeout=10)
    check("exit after shutdown is status 0", code == 0, str(code))

    # header names are not case-sensitive, and other headers (Content-Type) may come first
    c4 = Client(proj)
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}}).encode()
    c4.p.stdin.write(b"content-type: application/vscode-jsonrpc; charset=utf-8\r\nCONTENT-LENGTH: %d\r\n\r\n" % len(body) + body)
    c4.p.stdin.flush()
    r = c4.read()
    check("header names in any case, other headers allowed", r is not None and r.get("id") == 1 and "result" in r, str(r))
    c4.notify("exit", None)
    try:
        c4.p.wait(timeout=10)
    except subprocess.TimeoutExpired:
        c4.p.kill()

    # without shutdown, exit is status 1; a request before initialize is refused
    c2 = Client(proj)
    r = c2.request("textDocument/hover", {**td, "position": {"line": 0, "character": 0}})
    check("a request before initialize is refused", r.get("error", {}).get("code") == -32002, str(r))
    c2.notify("exit", None)
    check("exit without shutdown is status 1", c2.p.wait(timeout=10) == 1)

    # UTF-8 columns when the client offers them
    c3 = Client(proj)
    r = c3.request("initialize", {"capabilities": {"general": {"positionEncodings": ["utf-8", "utf-16"]}}})
    check("UTF-8 is chosen when offered", r["result"]["capabilities"].get("positionEncoding") == "utf-8")
    c3.notify("exit", None)
    c3.p.wait(timeout=10)

    shutil.rmtree(tmp)
    sys.exit(1 if failures else 0)

main()
