# vendor/

Monocypher (<https://monocypher.org>), unchanged, as bundled by the `ed25519` Lua module (which names it 4.0.3).
`txpm_ed25519.c` is ours: it includes both Monocypher sources in one file (the importer puts imported C files in one translation unit, and both define a `static hash_reduce`).
Only signature checking is used by txpm (`ed25519.texel`): `crypto_ed25519_check` is the standard Ed25519 of RFC 8032 (SHA-512),
and the same function `vpm` uses, so a key and a signature made for one verify in the other.
The licence (BSD-2-Clause or CC-0, your choice) is in `LICENCE-Monocypher.md`.
