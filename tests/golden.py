"""Frozen reference results for the stages of the compiler (lexer, parser, printer, module loader, checker, C backend), REPL sessions and debugger scripts.

The Nim compiler used to be the reference: tests/*_same.sh compared the texel stages with it. It is retired (docs/NIM_RETIREMENT.md). Its verdict is kept
as a SHA-256 of each stage's output per file in tests/golden/<stage>.txt, recorded at the commit tagged `nim-last` while every *_same comparison passed.
(The full outputs are far too big to commit: the IR alone would be about 100 MB.)

    python3 tests/golden.py            check every recorded result (builds the dump programs with build/texelc)
    python3 tests/golden.py --update   re-record all of them from the current compiler: only after an output changed ON PURPOSE and you looked at why
    python3 tests/golden.py lexer ir   only these stages

A file with no recorded result is reported but does not fail (a new test program); --update records it. A recorded file that no longer exists is dropped by --update.
From then on these are regression tests: they say "this stage still prints what it printed when it agreed with the Nim compiler", not "it is correct".
"""
import glob, hashlib, os, subprocess, sys

TEXELC = "./build/texelc"
G = "tests/golden"

def files(*pats):
    out = []
    for p in pats:
        out += sorted(glob.glob(p))
    return out

CORPUS = ["docs/examples/*.texel", "tests/programs/*.texel", "tests/programs/lib/*.texel", "std/*.texel", "selfhost/*.texel"]
# the programs the old comparisons left out, with their reasons: the loader comparison skipped macro users (the Nim `expand` ran them) and modules the Nim
# compiler never learned; the checker and backend comparisons skipped the same new modules
NEW_STD = ["std/thread.texel", "std/gc.texel", "std/path.texel", "std/fs.texel"]

def dump_of(prog, extra=()):
    return lambda f: run([f"./build/{prog}", f, *extra])

def run(cmd, stdin=None):
    r = subprocess.run(cmd, input=stdin, capture_output=True, text=True)
    return r.stdout + r.stderr          # the old scripts compared `2>&1`

def uses_macros(f):
    return any(l.startswith("macro ") or l.startswith("import std/ast") for l in open(f, encoding="utf-8"))

# stage: (dump program, corpus, how to get the output of one file)
STAGES = {
    "lexer":  ("tokens", files(*CORPUS, "tests/lexer_errors/*.texel"), dump_of("tokens")),
    "parser": ("astdump", files(*CORPUS, "tests/lexer_errors/*.texel", "tests/parser_errors/*.texel"), dump_of("astdump")),
    "printer": ("printdump", files(*CORPUS, "tests/parser_errors/valid_*.texel"), dump_of("printdump")),
    "modules": ("modulesdump", [f for f in files("docs/examples/*.texel", "tests/programs/*.texel", "selfhost/*.texel", "std/*.texel")
                                if f not in NEW_STD and not uses_macros(f)], dump_of("modulesdump")),
    "ir": ("checkdump", [f for f in files("docs/examples/*.texel", "tests/programs/*.texel", "selfhost/*.texel", "std/*.texel") if f not in NEW_STD],
           dump_of("checkdump")),
    "c": ("ccdump", [f for f in files("docs/examples/*.texel", "tests/programs/*.texel", "selfhost/*.texel", "std/*.texel") if f not in NEW_STD],
          dump_of("ccdump", ["--no-line"])),
}

# REPL sessions (tests/repl/*.txt on stdin) and debugger scripts (the ones tests/debug.sh checks against fixed text)
S = ["dbg", "tests/debug/session.texel"]
A = ["dbg", "tests/debug/abort.texel"]
DEBUG = {
    "break_bt_print_assign": (S, "break fib\nrun\nbt\nlocals\nprint n * 10\nprint n = 5\nprint n\nquit\n"),
    "break_in_loop": (S, "break 16\nrun\nprint i\ncontinue\nprint i\ncontinue\nprint i\ncontinue\n"),
    "start_next_step_finish": (S, "start\nnext\nnext\nnext\nprint p\nprint [p, p]\nstep\nbt\nfinish\ncontinue\n"),
    "post_mortem_abort": (A, "run\nbt\nlocals\nup\nprint xs\nprint sum\ncontinue\n"),
    "help_unknown_info_delete": (S, "help\nfoo\nbreak 6\nbreak fib\ninfo break\ndelete 1\ninfo break\ndelete\nstart\nlist\nup\ndown\nframe 0\ninfo locals\nprint 1 / 0\nprint n\nquit\n"),
    "missing_name_closure_bad": (S, "start\nprint nope\nprint fn(q: int) q\nbreak nofunc\ndelete x\nstep\nstep\nstep\nlocals\nquit\n"),
    "repl_post_mortem": (["repl"], "fn half(n: int): int\n  n / (n - 3)\n\nlet a = 5\n:debug on\nhalf(a - 2)\nbt\nprint n\nquit\nhalf(a)\n:break half\nhalf(10)\nlocals\ncontinue\n"),
    "repl_breaks_delete": (["repl"], "fn f(n: int): int = n + 1\n:break f\n:breaks\nf(1)\nn\ncontinue\n:delete\n:breaks\nf(2)\n"),
}

def sha(text):
    return hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()

def read_golden(name):
    path = f"{G}/{name}.txt"
    if not os.path.exists(path):
        return {}
    return {l.split(None, 1)[1].rstrip("\n"): l.split(None, 1)[0] for l in open(path, encoding="utf-8") if l.strip() and not l.startswith("#")}

def write_golden(name, results):
    os.makedirs(G, exist_ok=True)
    with open(f"{G}/{name}.txt", "w", encoding="utf-8") as out:
        out.write(f"# sha256 of the {name} output of each file, see tests/golden.py\n")
        for k in sorted(results):
            out.write(f"{results[k]}  {k}\n")

def results_of(name, update):
    """the sha of every item of one stage as the current compiler gives it"""
    if name in STAGES:
        prog, corpus, get = STAGES[name]
        if subprocess.run([TEXELC, "build", f"selfhost/{prog}.texel", "-o", f"build/{prog}"], capture_output=True).returncode != 0:
            sys.exit(f"FAIL: could not build selfhost/{prog}.texel")
        return {f: sha(get(f)) for f in corpus}
    if name == "repl":
        return {f: sha(run([TEXELC, "repl"], open(f, encoding="utf-8").read())) for f in files("tests/repl/*.txt")}
    return {k: sha(run([TEXELC, *cmd], inp)) for k, (cmd, inp) in DEBUG.items()}

def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    update = "--update" in sys.argv
    names = args or [*STAGES, "repl", "debug"]
    bad = new = total = 0
    for name in names:
        now = results_of(name, update)
        if update:
            write_golden(name, now)
            print(f"golden {name}: recorded {len(now)}")
            continue
        want = read_golden(name)
        if not want:
            sys.exit(f"golden {name}: nothing recorded (python3 tests/golden.py --update)")
        for k, h in sorted(now.items()):
            total += 1
            if k not in want:
                new += 1
                print(f"golden {name}: new, not recorded: {k}")
            elif want[k] != h:
                bad += 1
                print(f"golden {name}: DIFFERENT: {k}")
    if update:
        return 0
    # the compiled dump and the interpreted one must agree (the old lexer comparison did this for two files)
    for f in ["docs/examples/01_basics.texel", "tests/lexer_errors/mixed.texel"]:
        if "lexer" in names and run([TEXELC, "run", "--interp", "selfhost/tokens.texel", f]) != run(["./build/tokens", f]):
            bad += 1
            print(f"golden lexer: DIFFERENT (interpreted): {f}")
    print(f"golden: {total} results checked, {bad} differ, {new} new")
    return 1 if bad else 0

sys.exit(main())
