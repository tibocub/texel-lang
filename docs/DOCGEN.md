# Doc generator (design, 2026-12-24; nothing built yet)

Goal: write the docs in the code (`##` comments), and get from one model of the program: terminal help in the REPL, Markdown, HTML, man pages,
LaTeX, and the data an editor needs (hover text, parameters, go to definition). The tool lives in the standard library, written in texel.

## What the others do (what we take)

| Tool | Keeps | We take |
|---|---|---|
| rustdoc | Markdown in `///`, links by name (`[Vec]`), code examples run as tests, a JSON output | Markdown; links by name; **examples are tests** |
| Go (`go doc`, `go/doc`) | plain comments, a terminal command, the parser is a library | the terminal command; **the front end as a library** |
| Nim `docgen` | `##` comments, `runnableExamples`, HTML + JSON + index | the `##` spelling; examples that run |
| OCaml `odoc` | `(** *)`, cross references resolved by the compiler | references checked at doc time (a dead link is a warning) |
| Swift DocC | Markdown, a symbol graph in JSON that tools read | a documented, versioned JSON model; one source, many outputs |
| Zig autodoc | `///`, generated from the compiler's own data | the model comes from the compiler's parser, not a second parser |
| JSDoc / TSDoc | `@param` tags | nothing: types are in the signature, Markdown headings are enough |
| Python `help()`, Clojure `(doc f)`, Elixir `h f`, Julia `?f` | docs available at the prompt | `doc.gen(f)` in the REPL |

## The pieces

1. **`##` doc comments** (agreed in SYNTAX_NEXT.md). A block of `##` lines directly above a declaration (no blank line) is its doc. A `##` block at the top of a
   file, followed by a blank line, is the module's doc. Same for fields, methods, enum variants and interface members. `#` stays an ordinary comment.
   In the lexer they become a token attribute; in the AST a `doc: str` on declaration nodes (empty when there is none); the printer writes them back.
2. **Markup: CommonMark.** First paragraph = the summary line. Headings `# Params`, `# Returns`, `# Errors`, `# Panics`, `# Examples`, `# Deprecated` are
   conventions the renderers know (`- \`name\`: text` under Params). `[name]` or `[mod.name]` links to a symbol.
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

## Order of work

1. `##` in the lexer, parser, AST and printer (+ tests; the golden hashes change on purpose).
2. Move the front end to `std/syntax` (pure move: bootstrap and golden must not change).
3. `std/doc`: model, parser of the doc Markdown, `text` and `md` renderers; `texelc doc`. Document `std/` itself as the first user.
4. The `doc.gen` macro and the REPL shortcut.
5. Doc tests; `html`, `man`, `tex`, `json`.
6. Symbols, references, LSP; C header docs; the site builder.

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
