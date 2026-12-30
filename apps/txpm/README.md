# txpm: the texel package manager

`txpm` installs the packages a texel project needs, remembers exactly which ones it got, and keeps them in one store
shared by every project on the machine. It is written in texel (about 4,000 lines, tests included) and is the first
real program built to find what the language and the std still lack (`docs/APPS.md` keeps that friction log).

The design is in `txpm/` at the root of the repository (`README.md` and `design/`): why the store is shared, why the
index is signed, what the version rules are. This file says what is built and how to use it. The two do not always agree:
where they differ, this file describes the code.

## Layout

```
apps/txpm/
  txpm.texel        the command line (the only entry point)
  src/              every module, each with a *_test.texel next to it
```

| module | what it does |
|---|---|
| `manifest` | reads `package.yaml` (name, version, kind, `requires`, update policies) |
| `lock` | reads and writes `package.lock` (the graph of what was installed) |
| `store` | the shared store: add, verify, list and remove packages by content hash |
| `resolve` | turns `requires` into a lock: picks versions, copies into the store, writes `.txpm/deps.map` |
| `edit` | edits `package.yaml` as text, so comments and order stay |
| `fetch` | downloads a file (HTTP, `file://`) with a size limit |
| `index` | the signed package index: record formats, signatures, name ownership; both the reader and the registry's half |
| `client` | installs by name from an index: checks signatures, expiry and rollback, picks the version, downloads |
| `update` | what is newer than the lock, by each entry's policy; `info` text |
| `graph` | questions about the lock: `why`, `world` |
| `prune` | `gc`: which store entries no project uses |
| `shim` | launchers for programs installed with `-g` |

## Commands

Every command takes `-C DIR` (the project folder, default `.`) and `-g` (work on the programs installed for you instead).

| command | what it does |
|---|---|
| `install [NAME[@RANGE]]` (`i`) | no name: resolve `package.yaml` and write `package.lock`. With a name: add it first. `--from DIR` copies a source folder, `--link DIR` uses one in place, `--as NAME` renames the import, `--pin` / `--notify` / `--follow` set the policy, `--relock` accepts a package whose files changed under the same version, `-n` shows the plan and changes nothing |
| `remove NAME` (`rm`) | remove an entry and re-resolve |
| `list` (`ls`) | what the lock holds |
| `check` | every package of the lock is in the store with the files it had |
| `why PACKAGE` | every chain from `package.yaml` down to a package |
| `world` | what the project asked for, with the locked version and the policy |
| `outdated` | what the index has newer, by each entry's policy |
| `upgrade [NAME...]` (`u`) | take newer versions: the named entries, or with no names the `follow` ones. The plan comes first; `-n` stops there |
| `info owner/name` | versions (yanked marked), and the newest one's dependencies and targets |
| `search TEXT` | packages whose name or description contains the text |
| `gc` (`clean`) | remove store entries no project uses; `-n` to look first |
| `lint` | would this package be accepted for publishing? |
| `publish --owner NAME` | show the index record publishing would add; with `--to FOLDER --secret-file FILE` add it |
| `keygen FILE` | make a signing key for an index you run |

## The files

- **`package.yaml`** (yours, committed): `name`, `version`, `kind` (`lib`, `app`, `tool`), `requires`. An entry is
  `import_name: [owner/]name [constraint] [policy]`. Constraints are written `>= 1.2 < 3` (no comma); no constraint means
  any version.
- **`package.lock`** (txpm's, committed): for each package its exact version and its tree hash, and what its own imports mean.
  The same lock gives the same bytes on every machine.
- **`.txpm/deps.map`** (txpm's, not committed): what `import NAME` means in this project and inside each package. The
  compiler reads it, which is how two versions of one package can live side by side.
- **The store** (`TXPM_HOME`, else `~/.local/share/txpm`): `store/<tree hash>-<name>-<version>/`. A directory is named for its
  content, so it can be checked at any time and a package is complete or absent, never half there.

### Update policies

| policy | meaning |
|---|---|
| `pin` | never touched by `upgrade`; `outdated` says nothing. The default when you wrote a constraint |
| `notify` | `outdated` lists every newer version (a new major is marked); `upgrade` only takes it when you name it. The default with no constraint |
| `follow` | `upgrade` with no names takes the newest version that fits. The default in the world |

## The index

An index is a folder (or a web server serving one): `p/lo/OWNER/NAME` is an event log, one JSON line per publish or yank,
with a detached ed25519 signature next to it; `blobs/` holds the files by sha-256; `meta.json` is signed and carries a serial
number and an expiry; `names` is a signed list used by `search`. The client checks every signature, refuses an expired index
or a lower serial than it has seen, and refuses a file whose hash is not the one signed. A name belongs to the first owner
who published it, and a look-alike of a name another owner holds is refused.

Use one with `--index URL --key HEX` or `TXPM_INDEX` and `TXPM_INDEX_KEY`. `file://` is tested end to end; `http://` goes through
`std/http` and `https://` through `curl`, which only `fetch`'s own test has exercised.

## Programs: `install -g`

`txpm install -g NAME` puts an app or tool in the *world* (`<store>/world`, a project nobody works in) and writes a launcher in
`TXPM_BIN` (default `~/.local/bin`): a short script that points the compiler at the world's `deps.map` and runs
`texelc run --jit` on the program. Nothing is compiled, and it starts at once. A launcher txpm wrote starts with a marker line; a
file without it is never overwritten, and a library cannot be installed this way.

## Environment

| variable | meaning |
|---|---|
| `TXPM_HOME` | the store root |
| `TXPM_INDEX`, `TXPM_INDEX_KEY` | the index (a folder or URL) and its public key (64 hex digits) |
| `TXPM_BIN` | where launchers go |
| `TXPM_TEXELC` | the `texelc` a launcher runs (default: `texelc` from PATH) |

## Build and test

```sh
texelc build -O 2 apps/txpm/txpm.texel -o txpm
bash tests/txpm.sh        # the module tests, in every configuration of ./build/programs
bash tests/txpm_cli.sh    # the real command line: publish, install, upgrade, gc, launchers
```

## Not built yet

- A hosted registry, and uploading to one. The registry's half exists (`index.add_publish`) but nothing serves or receives it.
- Advisories (a signed list of bad versions, shown before every command that reads the lock), and a key-rotation procedure.
- `deliver = build` and `deliver = c` for programs (a native binary instead of a launcher), and `texel run NAME` to run a package without installing it.
- `native:` dependencies (system libraries, probed through pkg-config and friends).
- The lock does not record which index a package came from.
- `keygen` reads `/dev/urandom`, so it does not work on Windows. The launcher for Windows (`.cmd`) has not been run.
- `gc` takes no lock: an `install` running at the same moment could lose a package it has stored but not yet locked.
- Warnings in an installed program's source show every time it runs.
- `outdated` only looks at your project's own entries, not at the packages they pull in.
