# vendor/monocypher

Monocypher (<https://monocypher.org>) 4.0.3 as bundled by the `ed25519` Lua module, unchanged: `monocypher.c`, `monocypher.h`, `monocypher-ed25519.c`,
`monocypher-ed25519.h` and its licence (`LICENCE-Monocypher.md`, BSD-2-Clause or CC0, your choice).

`monocypher_all.c` is texel's: it includes both sources in one file, because the importer puts every imported C file into one translation unit and both
sources define a `static hash_reduce` and a `FOR` macro. The wrapper that texel code imports is `../monocypher.texel` (`import vendor/monocypher`).

The files are carried inside the compiler (`vendor_files` in `selfhost/modules.texel`) and written once to `$TEXEL_CACHE/vendor/monocypher-<hash>/`
the first time a program imports the wrapper, so nothing has to be installed. Updating Monocypher means replacing the five files and running
`tests/texelc/vendor_monocypher.texel`.
