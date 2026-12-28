# Roadmap

Kept so nothing is forgotten; the order is not fixed.

## Next
- **Resource measurement:** `--measure` is built. To add: the interpreter and JIT, generators, std functions on request.

## Later
- **Struct-side OOP** ("better than C"): interfaces for structs resolved at compile time, embedding, cleanup at scope end.
- **Threads:** hand data over without copying, parallel loops (ideas in `GOOSE_IDEAS.md`).
- **Texel's own REPL:** a server and client, so an editor can drive it.
- **I/O:** timeouts, UDP, TLS, standard input as a stream, `buffer(n)` for streams.
- **Interpreter:** redesign it for speed once the language is stable and the JIT is good. Do not tune the tree walker
  before then. Known costs: about 37 us per stream item and 320 us per task.
