# Editors and interactive development

Two parts: what `texelc lsp` does today, and what the best interactive environments do that texel could take. The second part is
a study and a plan, not a promise; nothing in it is built unless the first part says so.

## 1. `texelc lsp`

A language server (the Language Server Protocol over stdio) written in texel: the protocol layer is `std/lsp`, the language layer is
`selfhost/langserver.texel`. It answers from the compiler's own front end and doc model, so it cannot disagree with `texelc check`.

| Request          | What you get                                                                                                                                                                                                                                   |
|------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| diagnostics      | the error `texelc check` reports (the checker stops at the first one), on open, change and save; an error in an imported file is shown on that file; one in `std/` is shown on the `import`                                                    |
| `hover`          | the signature and the `##` doc comment of the name under the cursor; a local shows its kind and type when it is written or obvious                                                                                                             |
| `definition`     | a local (parameter, `let`, loop variable, pattern), a top-level name, `module` and `module.name`, a member through `self` or a typed local                                                                                                     |
| `documentSymbol` | the outline: types with their fields, methods and variants nested                                                                                                                                                                              |
| `completion`     | in scope: locals, this file, imports, the prelude, keywords; after `.`: members of a module, of `self`, of a local whose type is written or obvious (`let p = Point(...)`, `x: Point`); with no known type, the members of every type in sight |
| `signatureHelp`  | the parameters of the function or method being called, the current one marked; the fields of a struct for `Point(x: 1, ...)` (not yet for `Class.new(...)`)                                                                                    |
| `formatting`     | `texelc fmt` (whitespace and token spacing; the result must lex and parse to the same program)                                                                                                                                                 |

Columns are counted in UTF-16 units as the protocol says, or in UTF-8 bytes when the editor offers `utf-8` (Neovim does; the server accepts).

**What it does not do (yet).** It does not infer the type of an expression: `let x = f()` then `x.` lists every member, not those of `f`'s result.
It stops at the first error of a file, because the checker does. The compiler reads imported files from disk, so a change in another open buffer is seen after it is saved.
No references, rename, semantic tokens, inlay hints, code actions or workspace symbols. Measured on this machine: a change is answered in 0.04 to 0.1 s for files of 400 to 1,200 lines and in 0.7 s for the compiler's largest (5,400 lines);
every change runs a full check (no debounce yet). Memory is 10 to 70 MB for ordinary files and about 170 MB for the largest; over 800 edits of one file it moved
between 41 and 73 MB as the collector ran and did not climb.

**Set-up.** The command is `texelc lsp`, with no arguments. Only Neovim (0.12, with the built-in client) has been run against it, plus a script that speaks the protocol
and a fuzz script that sends malformed and hostile messages (bad JSON, wrong parameter types, unopened files, out-of-range positions, a 200 KB line,
5,000 open parentheses, header names in any case, a closed input); `tests/lsp.sh` runs all three, and skips the Neovim part when `nvim` is not installed. The others are the usual shapes of an LSP entry and have not been tried:

```lua
-- Neovim
vim.filetype.add({ extension = { texel = "texel" } })
vim.api.nvim_create_autocmd("FileType", { pattern = "texel", callback = function()
  vim.lsp.start({ name = "texelc", cmd = { "texelc", "lsp" }, root_dir = vim.fs.root(0, { "build.texel", ".git" }) })
end })
```

```toml
# Helix: languages.toml
[[language]]
name = "texel"
scope = "source.texel"
file-types = ["texel"]
roots = ["build.texel"]
comment-token = "#"
indent = { tab-width = 2, unit = "  " }
language-servers = ["texelc"]

[language-server.texelc]
command = "texelc"
args = ["lsp"]
```

```elisp
;; Emacs (eglot)
(define-derived-mode texel-mode prog-mode "texel" (setq-local comment-start "# "))
(add-to-list 'auto-mode-alist '("\\.texel\\'" . texel-mode))
(with-eval-after-load 'eglot (add-to-list 'eglot-server-programs '(texel-mode . ("texelc" "lsp"))))
```

VS Code and the other editors that want an extension need a small client that starts `texelc lsp` for `.texel` files and a grammar for colours; not written. Syntax colours come
from the editor (a grammar), not from the server, until semantic tokens exist.

## 2. What the best environments do

Facts below are from the projects' own documentation (linked at the end) unless marked *from experience*.

| Environment                                               | The ideas worth taking                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
|-----------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **SLIME** (Common Lisp)                                   | The editor talks to a **running image** (Swank), not to source files: evaluate a form where it stands, redefine one function in a live program. The debugger opens on a condition with its **restarts** and backtrace, and a frame can be inspected and re-run. An **inspector** walks any object. Compiler notes are drawn **in the source buffer**. Cross references (who calls, who sets, who macroexpands).                                                                                                                                  |
| **CIDER** (Clojure)                                       | nREPL: one connection for eval, completion, docs, test runs. **Eval at point** (the form around the cursor, the top-level form, the selection) with the result inline. A source-level **debugger modelled on Edebug**: breakpoints written in the code (`#break`, conditional with `:break/when`), step, evaluate in the stopped frame, see the locals. A **value inspector** with drill-down, back and paging. *Enlighten* mode shows the values of locals beside the code as it runs *(named in its docs; not detailed in what I could read)*. |
| **Pharo / Smalltalk**                                     | There is no "source file then run": everything is live objects. The debugger lets you **write the missing method and resume** the paused execution, so a failing run becomes a development step ("debugger-driven development"). The **moldable inspector** and **moldable debugger** let a library add its own views of its own objects. *From experience:* senders / implementors / references browsing is one keystroke.                                                                                                                      |
| **IntelliJ family** *(from experience)*                   | A full index of the project, so **rename and move are safe** (they change every real use and no lookalike), **inspections with quick fixes** (the lamp bulb), structural search and replace, completion by type with postfix templates, "evaluate expression" in the debugger, hot swap of method bodies.                                                                                                                                                                                                                                        |
| **rust-analyzer, gopls, clangd, ZLS** *(from experience)* | **Inlay hints** (inferred types, parameter names), run / test lenses above `main` and tests, "expand macro" in place, call hierarchy, code actions (add the missing import, fill the match arms). The LSP 3.17 spec has inlay hints, type hierarchy and inline values; call hierarchy and semantic tokens came in 3.16.                                                                                                                                                                                                                          |
| **DAP** (Debug Adapter Protocol)                          | One protocol between an editor and any debugger: breakpoints, stepping, `variables` (paged, with references so a value can be expanded), a side-effect-free `evaluate` for hovers. A debugger that speaks it works in every editor that has a client.                                                                                                                                                                                                                                                                                            |

What they share, in the order it pays off:

1. **The program is the live thing.** Eval, redefine and inspect against a running process, not edit-compile-run.
2. **One connection, many services**: diagnostics, docs, completion, eval, test, debug all through the same server, so the editor needs one setup.
3. **Results appear where the code is**: an inline value, a diagnostic in the line, a test pass or fail on the test.
4. **Errors are a place to continue from**, not an end: inspect the frame, fix, resume.
5. **Tools are extensible by the library author**: a type says how it is shown.

## 3. What texel already has for this

| Have                                                                                                                                     | Where                                 | Missing for a live workflow                                                         |
|------------------------------------------------------------------------------------------------------------------------------------------|---------------------------------------|-------------------------------------------------------------------------------------|
| An interpreter with the **same behaviour as compiled and jitted** (tested with `same`), so a result seen live is the result of the build | `texelc repl`, `run --interp`, `same` | a way to reach a running session from an editor                                     |
| A REPL that keeps variables, functions, types, macros, C imports across inputs; **a changed `.c` file is recompiled on the next input**  | `selfhost/repl.texel`                 | a machine-readable form of the same session                                         |
| A source-level debugger (break on lines and functions, step, next, finish, backtrace, locals, print, post-mortem at aborts)              | `selfhost/dbg.texel`, `texelc dbg`    | a DAP front for it                                                                  |
| A fast front end (0.1 s for an ordinary file)                                                                                            | `texelc check`                        | incremental checking of one function                                                |
| The documentation as data, with positions                                                                                                | `texelc doc`, `std/doc`               | cross references (who calls what)                                                   |
| Macros that can be expanded                                                                                                              | `comp`, the macro driver              | `texelc expand` prints the result for a file; there is no "expand in place" request |
| Typed IR with positions                                                                                                                  | `ir`, the checker                     | a map from source position to type, for hover on expressions and inlay hints        |

One gap that blocks several ideas at once: **a struct, class or enum cannot be printed** (`a P cannot be printed yet`). An inspector, `print` in the debugger, an inline
value, a REPL echo and a test failure message all need a default readable form of any value (`Point(x: 1, y: 2)`). That is a language and runtime feature, not editor work, and it comes first.

## 4. A plan, by value for cost

Each step is usable on its own and keeps the repo green.

1. **A default printed form for every value** (structs, classes, enums, arrays and maps of them, cycles cut): the REPL echo, `dbg`'s `print`, and test messages improve at once, and everything below needs it.
2. **More of the language server on what exists**: references and rename inside a project (needs a scope-aware index of uses, built from the parse tree), `workspaceSymbol`, folding ranges, document highlight, a debounce (do the check once the input is idle), and diagnostics for more than the first error once the checker can report several.
3. **Position to type**: have the checker record the type at each expression's position, then answer hover on any expression, type-aware member completion for every receiver, inlay hints for `let` types and parameter names, and go to type definition. The checker stops at the first error, so this also needs the last good program kept.
4. **Eval over the editor's connection**: custom requests on the same LSP connection (`texel/eval`, `texel/load`, `texel/reset`, `texel/macroexpand`, `texel/test`) backed by the REPL's engine, so an editor with no texel plugin can still use code lenses ("Run", "Eval selection") and a plugin gets inline results. The session keeps state; **redefining a function replaces it for later calls** (the REPL already does that), and a changed class definition needs a rule for live instances (methods swap; a field change is refused with a message naming it).
5. **A DAP adapter** over `dbg`'s engine: breakpoints, stepping, locals as expandable `variables`, hover `evaluate`. The debugger exists; this is the protocol on top, so every editor gets it.
6. **Inspector and inline values**: `texel/inspect` returns a value as a tree (the default printed form, one level at a time, the way DAP pages `variables`); a debug session or a REPL eval can show locals beside the lines that ran.
7. **Edit and resume** for the interpreter: stopped at an error, redefine the function, resume the frame (restart it from its entry), since the same source runs interpreted. This is Pharo's strongest idea and the one that depends most on steps 1, 4 and 5.
8. **Tests as part of the editor**: `test` blocks listed as lenses with pass / fail inline, re-run on save, which needs a runner for `test` blocks (`texelc test` only runs the examples in doc comments today).
9. **Library-defined views** (the moldable idea): a type may define how it prints and how it expands in an inspector; the default printed form of step 1 is the fallback.

Not planned: an IDE of our own. The aim is that any editor with LSP and DAP clients gets the whole workflow, and the dev tools stay ordinary texel programs (as the doc generator and this server are).

## Sources

- CIDER: [documentation](https://docs.cider.mx/cider/), [debugging](https://sources.debian.org/src/cider/0.19.0%2Bdfsg-2/doc/debugging.md), [interactive programming](https://cider-kr.readthedocs.io/ko/latest/interactive_programming/)
- SLIME: [manual](https://elpa.nongnu.org/nongnu/doc/slime.html), [debugger](https://www.chiark.greenend.org.uk/doc/slime/html/Debugger.html), [features](https://cliki.net/SLIME%20Features)
- Pharo: [Debugger-Driven Development (2026)](https://arxiv.org/abs/2603.02987), [the moldable inspector](https://scg.unibe.ch/archive/papers/Chis15a-MoldableInspector.pdf), [moldable exceptions](https://scg.unibe.ch/archive/papers/Chis24aMoldableExceptions.pdf)
- Protocols: [LSP 3.17](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/), [DAP](https://microsoft.github.io/debug-adapter-protocol/specification)
