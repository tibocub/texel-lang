# Doc generator (design, 2026-12-24; `std/markdown` and the HTML writer are built: see the status line below)

What other generators do, with sources: [DOCGEN_STUDY.md](DOCGEN_STUDY.md).

**Status (2026-12-24):** built and tested: `std/markdown` (CommonMark 0.31.2 + GFM tables, strikethrough, task lists: all 652 + 12 spec examples), and its writers `std/markdown/html`, `md`
(canonical Markdown, round trip checked), `tex` (all examples compile with pdflatex), `man` (all examples read clean with groff -ww) and `text` (terminal, optional styles from `std/terminal`).
`texelc doc FILE...` reads the `##` comments (from the gaps between tokens, tied to the declaration on the next line, so the lexer, parser and AST did not change) and prints the model as JSON; it matches
`docs/doc_example/expected/geometry.json` as data (`tests/doc_model.sh`). `texelc doc --format md` (`std/doc/md_page`) writes the Markdown page, character for character the hand-written `expected/geometry.md`. `--format html` (`std/doc/html_page`; `-o DIR` writes `NAME.html` and `texel-doc.css`) writes the HTML page: a sidebar, a `<section>` per item with the same anchors as the Markdown page, signatures in `kw`/`name`/`ty` spans with the module's own types linked, examples as `<pre class="texel">`. `expected/geometry.html` was written by hand first and then replaced by what the renderer writes, after each difference was judged: no search box or script yet (nothing behind them), the sidebar list on one line, the doc text keeping the source's own line breaks, member ids that are the anchors (`#shape-circle`), every member list laid out the same way, and `&quot;` inside code as in the CommonMark spec; `tests/doc_model.sh` also checks that the tags balance. `--format man` (`std/doc/man_page`) writes a section 3 page (NAME, SYNOPSIS, DESCRIPTION, TYPES, FUNCTIONS, CONSTANTS, FILES, SEE ALSO) from the text through `std/markdown/man`, with no date in the title so the output is reproducible; `expected/geometry.3texel` is what the renderer writes after the same judging as the HTML page (links set in bold inline, section titles as bold lines, code blocks indented by the writer's `.RS`), and `tests/doc_model.sh` has groff read it with every warning on. `--format text` (`std/doc/term`, with `--item PATH` and `--all` for private items) writes what the REPL will show, checked against the transcript `expected/repl.txt` (`tests/doc_repl.py`). `doc.gen(x)` works in any program, compiled, interpreted or in the REPL, with no REPL support: the module loader (`selfhost/modules.texel`) replaces the call by a string literal while it resolves names, like `embed`. `x` is an imported module, something in it (`geo.area`, `geo.Polygon.sides`) or a name of the module itself; the options are `private: true` and `format: "text" | "md" | "html" | "man" | "json"`. The form is spelled with the name `std/doc` is imported as (`import std/doc as d` gives `d.gen(x)`), or `doc` when it is not imported; a variable, parameter, loop variable or match binding called `doc`, or an import of another module with that name, takes the name back (the check covers the whole file, not one scope). Next: the other renderers over the writers (checked against `docs/doc_example/expected/`), `std/colors`, `docutils/highlight`, `texelc doc`, `doc.gen` and the LSP.

Goal: write the docs in the code (`##` comments), and get from one model of the program: terminal help in the REPL, Markdown, HTML, man pages,
LaTeX, and the data an editor needs (hover text, parameters, go to definition). The tool lives in the standard library, written in texel.

## What the others do (what we take)

| Tool                                                         | Keeps                                                                                 | We take                                                           |
|--------------------------------------------------------------|---------------------------------------------------------------------------------------|-------------------------------------------------------------------|
| rustdoc                                                      | Markdown in `///`, links by name (`[Vec]`), code examples run as tests, a JSON output | Markdown; links by name; **examples are tests**                   |
| Go (`go doc`, `go/doc`)                                      | plain comments, a terminal command, the parser is a library                           | the terminal command; **the front end as a library**              |
| Nim `docgen`                                                 | `##` comments, `runnableExamples`, HTML + JSON + index                                | the `##` spelling; examples that run                              |
| OCaml `odoc`                                                 | `(** *)`, cross references resolved by the compiler                                   | references checked at doc time (a dead link is a warning)         |
| Swift DocC                                                   | Markdown, a symbol graph in JSON that tools read                                      | a documented, versioned JSON model; one source, many outputs      |
| Zig autodoc                                                  | `///`, generated from the compiler's own data                                         | the model comes from the compiler's parser, not a second parser   |
| JSDoc / TSDoc                                                | `@param` tags                                                                         | nothing: types are in the signature, Markdown headings are enough |
| Python `help()`, Clojure `(doc f)`, Elixir `h f`, Julia `?f` | docs available at the prompt                                                          | `doc.gen(f)` in the REPL                                          |

## The pieces

1. **`##` doc comments** (agreed in SYNTAX_NEXT.md). A block of `##` lines directly above a declaration (no blank line) is its doc. A `##` block at the top of a
   file, followed by a blank line, is the module's doc. Same for fields, methods, enum variants and interface members. `#` stays an ordinary comment.
   In the lexer they become a token attribute; in the AST a `doc: str` on declaration nodes (empty when there is none); the printer writes them back.
2. **Markup: CommonMark.** First paragraph = the summary line. Headings `# Params`, `# Returns`, `# Errors`, `# Panics`, `# Examples`, `# Deprecated` are
   conventions the renderers know (`- name: text` under Params). `[name]` or `[mod.name]` links to a symbol.
3. **Examples are tests.** A fenced block marked `texel` is a program; lines `# expect: ...` inside it are checked, as in `tests/programs`. `texelc test --doc`
   runs them in every configuration the test matrix has. A block marked `texel,ignore` is shown only.
4. **The model** (versioned, `std/doc`): modules, items (fn, macro, struct, class, enum, interface, const, var, alias, import), each with: kind, name and path,
   visibility (`_` private), tags (`@posix`...), attributes (`@nogc`, `@export`), generics, params (name, type text, default text, `var`/`ref`/`own`), result,
   `noreturn`/`gen`/`async`, children (fields, methods, variants), implemented interfaces, source span (file, line, column, end), and the parsed doc (summary,
   sections, examples, links). A JSON form of the model is the interface for editors, site generators and other tools.
5. **Renderers** (pure texel over the model, so they run everywhere, wasm included): `text` (terminal, optional ANSI), `md`, `html` (one file per module, an
   index for search), `man` (roff), `tex`, `json`.
6. **Front end as a library.** The model is built from the real parser. `selfhost/{diag,ast,lexer,parser,printer}.texel` (about 2,400 lines, importing only
   `std/str`) move to `std/syntax/`; the compiler imports them from there. Then `std/doc`, `texel fmt` (keeping comments), a linter and an LSP server are
   ordinary texel programs over the same parser, not private compiler internals.
7. **REPL and compile time.** `import mylib as lib` then `print(doc.gen(lib))` or `print(doc.gen(lib.f))`. `doc.gen` is a macro: it receives the name, asks the
   compiler for the file behind it (a small new compile-time call), and expands to `doc.render_text(doc.parse(<the source text as a literal>), path)`.
   The expansion is an ordinary expression, so compiled, interpreted and jitted programs behave the same, nothing is stored in a binary unless the program
   uses `doc`, and the REPL needs no special case. `:doc name` in the REPL is a shortcut.
8. **Commands.** `texelc doc FILE|std/NAME [--format text|md|html|man|tex|json] [-o DIR]`, `texelc test --doc`. Later: `texelc symbols` (definitions and references,
   from the checker) and an LSP server for hover, go to definition and completion.
9. **Later:** docs of imported C declarations (libclang hands out the Doxygen comment of each declaration), source links (`file#L42`) so a page can point at a
   line of the compiler, the static site builder (README TODO) reading the JSON.

## What it looks like

`docs/doc_example/geometry.texel` is a real module (it compiles, and its examples print what the docs say) written with `##` comments. Next to it,
`docs/doc_example/expected/` has what each output must be, written by hand before the generator exists; they become golden tests when it does:

| File                       | What it is                                                                                                                                      |
|----------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------|
| `expected/repl.txt`        | a REPL session: `doc.gen` of a module, a function, a type, a class (with and without `private`), a deprecated function, an error                |
| `expected/geometry.md`     | Markdown, one page, links by anchor, a "source" link with the line                                                                              |
| `expected/geometry.html`   | one self-contained page (works without scripts), sidebar, anchors, type names that link, a badge for `deprecated` and for a tag such as `posix` |
| `expected/geometry.3texel` | a man page (section 3, "library"); renders cleanly with `groff -man`                                                                            |
| `expected/geometry.tex`    | LaTeX (`hyperref`, `fancyvrb`, characters escaped); `--standalone` or only the body                                                             |
| `expected/geometry.json`   | the model itself (version 1): what editors, site builders and other tools read                                                                  |

## Doc comment syntax (the rules the example shows)

- A line starting with `##` is a doc line: the `##` and one space are removed; a bare `##` is an empty line. Inside a fenced block the indentation is kept.
  A line starting with a single `#` is an ordinary comment and is never documented (see `_square` in the example).
- A block of doc lines **attaches to the declaration right below it**: no blank line between, and a tag line (`@posix`) or an attribute between them is fine.
  It works for `fn`, `macro`, `struct`, `class`, `enum`, `interface`, `const`, `var`, `type`, and for the fields, methods, enum variants and interface members inside them.
- The first doc block of a file, if a blank line follows it, is the **module's** doc.
- The text is CommonMark. The first paragraph is the summary (what lists and the REPL show next to a name). A line break in the source is a space.
- Headings the tools know: `Params`, `Returns`, `Errors`, `Panics`, `Safety` (for `unsafe` code), `Examples`, `See also`, `Deprecated`. Any other `# Title` is kept as a section.
  Under `Params` a list of `- name: text` documents the parameters, with the name bare (no backticks: the tool knows the signature, and styles it as code in every output); a name that is
  not a parameter is a warning, so is a parameter that is missing when the section exists. In running text a parameter is named plainly. Backticks are for code, as in Markdown.
  `Deprecated` marks the item (badge, strike in editors, a warning where it is used, later).
- `[name]` is a link. It is looked up in the module (`[area]`), as a member (`[Shape.Circle]`), then in the imports (`[std/str.trim]`, `[geo.area]`). A link that finds
  nothing is a warning of `texelc doc`, not an error.
- A fenced block marked `texel` is an example: a program fragment whose `# expect:` lines say what it prints. `texelc test --doc` runs them compiled and interpreted;
  a block marked `texel,ignore` is shown and not run; any other language is only shown. A block that has a `fn main` is a whole program (it imports what it uses). Any other block is run inside a `fn main` written after the module's own source, so the names of the module, private ones too, are in scope (a module that has its own `fn main` needs a `fn main` in the example). Built: `texelc test --doc FILE...` runs each example compiled and interpreted, prints `FAIL file: item, example N: ...` with what was wanted and what came out (or the compiler's error), and exits 1 on any failure; `tests/doctest.sh` runs it over `docs/doc_example` and every std file with examples. An `# expect:` line is the text after `# expect: `, spaces inside it included. The program is written to a hidden `.doctest_*` file next to the module so its relative imports work, and removed afterwards.
- Private things (a name starting with `_`) are left out of every output unless `private: true` / `--private`; the JSON always has them, with `"vis": "private"`.
- What is documented is read from the source, not from the compiled program: signatures are shown as written (`fn area(s: Shape): f64`), with defaults, `var`/`ref`/`own`
  and tags, so nothing is lost to type inference.

## The REPL API (`import std/doc`; in the REPL it is already imported)

```
doc.gen(x)                        # text for the terminal: x is a module, type, function, method, field, variant or constant
doc.gen(x, format: "md")          # "text" (default), "md", "html", "man", "tex", "json"
doc.gen(x, private: true, width: 100)
doc.source(x)                     # the declaration's source text, with its file and line (what "go to definition" shows)
doc.items(x)                      # the model as values (array[doc.Item]) for a program that builds its own output
doc.find(x, "shape")              # the items of x whose name or summary contains the text
```
`doc.gen` and the others are macros: the argument is a name, and the expansion carries the source text and parses it when run (see "REPL and compile time" above), so
a compiled program that never mentions `doc` pays nothing, and the REPL, the interpreter, the JIT and a compiled program behave the same.
`:doc x` in the REPL is a shortcut for `print(doc.gen(x))`, and `x?` shows the same for the thing under the cursor of a line editor that supports it.

## Editors and IDEs

The goal is that an editor learns everything from the same model, so nothing is written twice.

- **A language server written in texel** (`texelc lsp`), built on `std/syntax` (parser) and `std/doc` (model and Markdown), so it needs no other program. What it answers,
  and where each answer comes from:

| Editor feature (LSP)                                      | Comes from                                                                                                                                              |
|-----------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------|
| hover                                                     | the item's doc, as Markdown (`MarkupContent` is CommonMark, which is why the doc markup is CommonMark)                                                  |
| signature help (the parameters while you type a call)     | `params`, with each parameter's text from the `Params` section                                                                                          |
| go to definition, peek, find declaration                  | `at` (file, line, column) of the item the name resolves to                                                                                              |
| document symbols, outline, breadcrumbs, workspace symbols | the model's tree (`kind`, `name`, `children`, `at`)                                                                                                     |
| completion, with the summary as its detail                | the items in scope, `sig` and `doc.summary`                                                                                                             |
| diagnostics                                               | parse and check errors as they are today; doc warnings (dead `[link]`, a `Params` name that is not a parameter, a public item without a doc when asked) |
| semantic highlighting, deprecated strike-through          | `kind`, `deprecated`, `vis`                                                                                                                             |
| code lens "Run example" and "Run test"                    | the `texel` fenced blocks and, later, `test` blocks                                                                                                     |
| formatting                                                | `texelc fmt` (it keeps `##` comments: it only touches whitespace)                                                                                       |
| rename, find references                                   | later: it needs the checker's name resolution, not only the parser                                                                                      |

- **Clients are thin.** `editors/vscode/` (a TextMate grammar and `language-configuration.json` today) gets a few lines that start `texelc lsp`; Neovim, Helix, Emacs (`eglot`),
  Zed and JetBrains (LSP4IJ) use the same server with a few lines of their own configuration. A tree-sitter grammar for highlighting and folding in editors that use it is a
  separate small project and does not block anything.
- **Other tools** (a site generator, a search index, a plugin in a language that cannot call texel code) read `texelc doc --json`; the model is versioned (`"model": 1`).

## Markdown in, many formats out (libraries first, the doc tool on top)

The doc tool, the REPL's `doc.gen`, the language server's hover and a later static-site builder all do the same two things: **read** Markdown and **write** it
(or HTML, LaTeX, a man page, terminal text) again. So these are libraries of the standard library, and `std/doc` is only their first user.

```
std/markdown            parse(text): Doc          CommonMark + GitHub tables, strikethrough, task lists, autolinks; every node keeps its source line and column
std/markdown/html       to_html(doc, opts): str   the same HTML the CommonMark spec's examples show (that is the test)
std/markdown/md         to_md(doc, opts): str     a canonical re-writer (what a future `texel fmt` of doc comments uses)
std/markdown/tex        to_tex(doc, opts): str    LaTeX body, characters escaped
std/markdown/man        to_man(doc, opts): str    roff
std/markdown/text       to_text(doc, opts): str   terminal text: wrapped at a width, indented; styles come from std/terminal
std/html                escape, a small element builder (what pages and templates are made of)
std/json                exists
std/colors              colour values (RGB, hex, names, conversions); knows nothing about any output format
std/terminal            ANSI escapes, is-a-terminal, width; takes std/colors values
docutils/highlight      NOT in the core std (decided 2026-12-24, as Nim keeps `highlite` in its `docutils` package): a TokenClass enum, Span(kind, text) and tokenizers
                        by language name (texel, c, json, sh); it returns classes, never colours. Each writer styles them: html writes class names, tex a macro
                        per class, text asks std/terminal. It ships with the doc tools and is not embedded in every binary.
```

- **`std/markdown` does not import `std/highlight`.** A writer takes an optional `highlight: fn(lang: str, code: str): array[Span]`; the doc tool passes the real one. So a program that only
  renders Markdown does not pull in the lexer. Nim splits it the same way: `highlite` (in its `docutils` package, not in the core library) only tokenizes, and the HTML and LaTeX styling is in `rstgen`.
- **One tree, not an event stream.** The tree is a `Node` enum (`Doc`, `Heading(level, ...)`, `Paragraph`, `List`, `Item`, `CodeBlock(info, text)`, `Quote`, `Table`, and inlines `Text`,
  `Code`, `Emph`, `Strong`, `Link(dest, ...)`, `Image`, `SoftBreak`, `HardBreak`, plus `Custom(kind, attrs, children)` for what a tool adds). A tree is easy to *change*: the doc tool finds
  the `# Params` heading and takes its list, resolves links, builds a table of contents, or cuts the first paragraph as the summary. (pulldown-cmark, from memory, uses an event stream
  because it is faster and allocates nothing; for texel the editing is worth more than the speed, and a doc comment is a few lines.)
- **Each writer is one function over a `match` on the node kind.** `match` is exhaustive in texel, so adding a node kind **does not compile until every writer handles it**. That is the
  reason to prefer it to an interface of 25 methods with empty defaults, where a new kind is silently ignored by a writer someone forgot.
- **Writers are the pandoc idea** (one document tree, many readers and writers; from memory, to read again when we build the second writer). What a format cannot show is dropped
  with a warning, never silently: raw HTML in a comment is kept by the HTML writer and warned about by the others.
- **`[name]` is the one place we leave CommonMark.** The spec says a `[name]` with no link definition is plain text. The parser takes an option (`refs: true`) and produces
  `Link(ref: "name")` nodes instead; the doc tool resolves them (or warns) and every writer then sees an ordinary link.
- **The doc model carries Markdown text, not a tree.** `Item.doc` keeps the comment text, and the JSON has the same text; a consumer that wants a tree calls `markdown.parse`. So the model stays
  small and stable, and a program in another language only needs a CommonMark library.
- **The same libraries serve other programs.** A site builder is `read page -> split front matter -> markdown.parse -> resolve links -> to_html -> template -> write`; the front matter
  needs a small `std/toml` (later). The repo's own `docs/*.md` can be processed the same way, with `[area]`-style links into the code (what Nim's `nim book` does with its guides).
- **Test: the CommonMark spec's own examples** (about 650, each a Markdown text and the HTML it must give; published as `spec.json`; the licence and the exact count to be checked when we
  vendor it). The parser starts with the part the doc comments need and each spec section is turned on as it passes; GitHub's extensions have an example list of their own. Round trip
  (`parse -> to_md -> parse` gives the same tree) and the golden files of `doc_example/expected/` come after.
- **Order:** this library does not depend on the `##` work in the lexer, so it can be built first or alongside it; the doc tool's renderers (step 3) need it.

## Decisions on the study's open questions (2026-12-24)

1. **Every line of an example stays visible.** No hidden-line marker.
2. **Notes and warnings are plain block quotes** (`> Note: ...`); no alert syntax.
3. **Examples are fenced blocks in comments**; no new language form.

## Order of work

1. `##` in the lexer, parser, AST and printer (+ tests; the golden hashes change on purpose).
2. Move the front end to `std/syntax` (pure move: bootstrap and golden must not change).
3. `std/doc`: model, parser of the doc Markdown, `text` and `md` renderers; `texelc doc`. Document `std/` itself as the first user.
4. The `doc.gen` macro and the REPL shortcut.
5. Doc tests; `html`, `man`, `tex`, `json`.
6. `texelc lsp` (hover, definition, outline, completion, signature help) and the VS Code client; symbols and references from the checker; C header docs; the site builder;
   a tree-sitter grammar.

The files in `docs/doc_example/expected/` are the acceptance test of steps 3 to 5: each renderer must produce its file byte for byte (HTML and LaTeX included), and `geometry.texel`'s
examples must pass `texelc test --doc`.

## Decisions (taken 2026-12-24)

- **A.** The attachment rule and the module doc rule above: accepted.
- **B.** CommonMark with conventional headings, no `@param` tags: accepted.
- **C.** The front end moves to `std/syntax` (step 2): accepted. fmt, doc, a linter and an LSP server become ordinary texel programs.
- **D.** Examples are checked by `texelc test --doc` (compiled and interpreted), which `tests/run.sh` runs over the examples of `std/`, so the docs we ship cannot go
  stale. They are not run by a normal build. `texel,ignore` opts a block out.
- **E.** One user-facing binary, `texel` (run, build, doc, fmt, test, repl...), built from the same sources as today's `texelc`. Slim builds of the same sources are
  extra steps of `build.texel` that leave modules out: compiler only (no libffi, no interpreter), interpreter only (no C compiler needed at run time), doc only
  (no libclang, no libffi). A binary also acts by the name it is called by (`texel-doc` is a link to `texel` that behaves as `texel doc`), as busybox does.
  The rename `texelc` to `texel` is one commit of its own, after the renaming branch is merged.
