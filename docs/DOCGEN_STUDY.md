# What other doc generators do (and what we take)

Read on 2026-12-24 for the doc generator (`DOCGEN.md`). Each fact below was read on the tool's own documentation page; where a page could not be read, it says so
and nothing is claimed. Nothing here is about how much people like a tool: the pages do not say, and this file does not guess.

Not read (the pages failed or served no text): **Swift DocC** (every page returned only a title), **Javadoc's Markdown comments** (JEP 467, HTTP 403), and
the **rustdoc JSON, theme and source-link pages**. Nim was read from the clone in `~/Code/nim-lang/doc/docgen.md`.

## The tools, side by side

| Tool | Comment form, what it attaches to | Parameters, returns, errors | Links | Examples |
|---|---|---|---|---|
| **rustdoc** | `///` the item below, `//!` the enclosing module | no tags. Sections by heading: `# Panics`, `# Examples` are the ones the page names. Types are not repeated in prose because rustdoc links the types of the signature | ``[`Bar`]``, `[Bar]`, `[bar](Bar)`; backticks are optional; `struct@Foo`, `fn@Foo` pick a kind; resolved in the scope of the item; an unresolved local link warns | fenced blocks are compiled and run (`cargo test --doc`); `ignore`, `no_run`, `should_panic`, `compile_fail`; a line starting `# ` is hidden in the page and still compiled; `fn main` is added around the block |
| **Go** | `//` lines directly above a top-level declaration, no blank line | no markup at all: "Named parameters and results can be referred to directly in the comment, without any special syntax like backquotes" | `[Name]`, `[pkg.Name]`, `[Type.Method]` | the page says nothing about running them; code blocks are indented lines; `gofmt` rewrites doc comments to one canonical form |
| **Nim** | `##` after the declaration (inside the body) or at the top of a file; only exported (`*`) names are documented | RST and basic Markdown mixed; no tags | ``[proc f]``, `[f]`, or RST `` `f`_ ``; a link to another module needs `.. importdoc::` and an `.idx` file made by an earlier run | `runnableExamples:` is **real code** in the module (not a comment): it is compiled and run by `nim doc`, shown in the docs |
| **Julia** | a string literal directly before the object | by convention: signature indented 4 spaces, then one imperative sentence ending in a period; `# Arguments` list only for complex functions | ``[`bar!`](@ref)`` | ```` ```jldoctest ```` with `julia>` prompts, output below; checked by Documenter.jl |
| **Elixir** | `@doc """..."""` before the function; `@moduledoc` for the module | none: Markdown prose and an `## Examples` heading; argument names are read from the code | backticks and names: `` `MyApp.Hello.world/1` ``, `` `t:values/0` `` for a type | `iex> call` then the value on the next line; run by ExUnit doctests |
| **Dart** | `///` the declaration below | prose: "[path]" in square brackets names a parameter; the page prefers prose to tags | `[name]`, `[Class.member]` | fenced blocks; `{@example path#region}` embeds a file |
| **Zig** | `///` the declaration below, `//!` the enclosing namespace; one in the wrong place is a compile error | prose | not on the page read | a `test` named like a declaration is its doctest, run by `zig test` |
| **JSDoc / TSDoc** | `/** ... */` before the declaration | `@param name - text` (TSDoc: the hyphen is required; JSDoc: `{type}` in braces, optional hyphen), `@returns` | `{@link Name}` | `@example` + a fenced block, shown only |
| **odoc (OCaml)** | `(** ... *)` before or after, no blank line between | `@param id text`, `@return`, `@raise` tags | `{!Foo.bar}`; resolves only if the target was compiled | not on the page read |
| **Javadoc** | `/** */` before classes, methods, fields | `@param name text`, `@return`, `@throws`; inline `{@code x}` | `{@link #method(int) text}`; DocLint reports "references to undeclared items" | `{@snippet}` can be validated by external tools |
| **Doxygen** | `/** */`, `///`, or `///<` after a member | `\param[dir] name text`, `\return`, `\throw`; `\param` warns when the name is not a parameter | Markdown links become `\ref`; `\sa` | `\example` includes a source file |

## What the pages say that matters to us

1. **Nobody needs backticks around a parameter name.** Go says it outright; rustdoc, Dart and Julia use plain prose and tell authors not to repeat the signature. The tag
   languages (Javadoc, JSDoc, TSDoc, odoc, Doxygen) mark the name with a tag, not with backticks. Backticks in Markdown mean "this is code" and are for code only.
2. **The tag systems are an old design, and their own people say so.** TSDoc's home page says JSDoc "is not rigorously specified" and that each tool has "its own flavor of
   syntax extensions", which "can lead to frustrating incompatibilities". We have one tool and one grammar, so we do not need tags.
3. **A summary line is universal.** Elixir, Julia, Dart and rustdoc all say the first sentence or paragraph is what lists, search and hover show.
4. **Running the examples is the feature that keeps docs true.** rustdoc, Nim, Julia, Elixir, Zig and Python's `doctest` all do it; the tools that only show examples (JSDoc,
   TSDoc, Doxygen) are the ones with no check.
5. **Links are checked by the better tools:** rustdoc warns on an unresolved link, Doxygen on a missing parameter, Javadoc's DocLint on an undeclared reference.
6. **Nim's cost is a mixed markup.** Its docs support RST and Markdown at once; its own guide needs a separate file (`markdown_rst.md`) and rules for backtick-underscore links,
   escaped backticks and ambiguity between a `proc` and a `template` of the same name. One markup (CommonMark) avoids that.
7. **Nim's cross-module links need index files made earlier** (`.idx`, `--index:only`), and the page warns of failures when they are missing or stale. Since our tool reads the
   source of every module an item mentions, it needs no index file.
8. **Nim's generated search needs a web server** (its guide: "to get search (dochacks.js) to work locally, you need a server otherwise CORS will prevent opening file:// urls").
   A search index loaded with a plain `<script src=...>` works from a file; our HTML target does that.
9. **rustdoc's search by type signature (`usize -> vec`) is described by its own page as "still a buggy, experimental, work-in-progress feature"**. Search by name and kind is
   the part to copy first.
10. **The REPL tie-in exists in two places:** Julia's `?name` prints the docstring, stored at run time in a per-module table; Elixir stores docs in the compiled file and reads
    them with `Code.fetch_docs/1` (so a module defined in the shell, with no file, has none). Ours embeds the text only when a program uses `doc.gen`.

## What we take, and what we change in `DOCGEN.md`

- **Parameters are named without backticks.** A `# Params` list item is `- name: text`; the tool knows the signature, so it recognises the name, styles it as code in every
  output, and warns when the name is not a parameter (Doxygen's check). In running text a parameter is named plainly, as Go does; the example module's prose now says
  "the shape" more often than "s".
- **Backticks stay for code in prose** (`circle R`, `err`), and for nothing else.
- **`[name]` links, as rustdoc, Go, Dart and Nim.** No `{@link}`, no `` `name`_ ``. Optional `[fn@name]` to choose between two things of one name (rustdoc's `fn@`).
- **Examples are fenced blocks that run** (rustdoc, Julia), with `# expect:` lines as the output check (the form our test files already use); `texel,ignore` for show-only.
- **Public by default, a leading `_` hides** (Nim exports with `*`; Go with a capital): already so.
- **Warnings, not errors**, for dead links and `Params` mismatches, with a flag to make them errors in CI (rustdoc's `deny` lints, not read on its page: to check).

## Open questions this study leaves

1. **Hidden setup lines in examples** (rustdoc's `# ` prefix): an example often needs two lines of setup that would only distract. Allow a marker, or keep every line visible?
2. **Notes and warnings** (`> [!NOTE]` as GitHub Markdown writes them, Nim's `.. note::`, rustdoc's `<div class="warning">`): worth one convention, or leave to plain block quotes?
3. **Should an example be able to be real code**, as Nim's `runnableExamples` is (checked by the compiler and highlighted by editors with no extraction), at the price of a new
   form in the language? Our default is comments plus extraction, which adds no syntax.
