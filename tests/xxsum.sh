#!/usr/bin/env bash
# xxsum against the reference `xxhsum`: the same commands on the same files must print the same lines and end with the same status.
#   bash tests/xxsum.sh            builds apps/xxsum and compares with tests/xxsum/expected.txt
#   XXSUM_FLAGS="--cc clang --sanitize ..." builds with those texelc options;  XXSUM_RUN="command" runs that command instead of a build
#   XXSUM=/path/to/xxhsum bash tests/xxsum.sh --record     writes expected.txt from the reference (xxHash 0.8.5, built from ~/Code/xxHash/cli)
# Only standard output and the exit status are compared, except where a scenario says `E` (the lines --warn writes to the error stream).
# Errors about unreadable files are worded differently on purpose and are not compared.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
export LC_ALL=C   # the order of `list*.sum` is part of the expected output
expected=$root/tests/xxsum/expected.txt
record=0; [ "${1:-}" = "--record" ] && record=1
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
if [ -n "${XXSUM_RUN:-}" ]; then
  # any command that runs xxsum: `texelc run --interp apps/xxsum/xxsum.texel --` (the `--` keeps options like --tag for xxsum), or `qemu-ppc64 /path/to/a/cross/built/xxsum`
  X=$work/xxsum; printf '#!/bin/sh\nexec %s "$@"\n' "$XXSUM_RUN" > "$X"; chmod +x "$X"
elif [ -n "${XXSUM:-}" ]; then X=$XXSUM; else
  X=$work/xxsum
  "${TEXELC:-$root/build/texelc}" build -O 1 ${XXSUM_FLAGS:-} "$root/apps/xxsum/xxsum.texel" -o "$X" >"$work/build.log" 2>&1 || { cat "$work/build.log"; echo "xxsum: build failed"; exit 1; }
fi
mkdir "$work/w" && cd "$work/w" || exit 1

# the files: a few bytes, nothing, a space and a newline and a backslash in names, and 337,000 bytes (five 64 KiB reads)
printf 'hello\n' > a.txt
: > empty.txt
printf 'x' > "sp ace.txt"
printf 'back' > 'back\slash.txt'
printf 'line' > $'new\nline.txt'
seq 1 60000 > big.txt
mkdir d && printf 'in dir\n' > d/f.txt

out=$work/transcript
: > "$out"
# t [E] COMMAND...: the command with `xxsum` as the program, its output and its status
t() {
  local err=0; [ "$1" = E ] && { err=1; shift; }
  echo "\$ xxsum $*" >> "$out"
  "$X" "$@" >> "$out" 2> "$work/err"
  local rc=$?
  # standard error comes after standard output: xxhsum buffers the one and not the other
  [ $err = 1 ] && sed 's/^/stderr: /' "$work/err" >> "$out"
  echo "rc=$rc" >> "$out"
  # the reason a file could not be read is worded by the system (or by texel): not compared
  sed -i "s/^\(.*Could not open or read '.*': \).*\.$/\1REASON./" "$out"
}
# u COMMAND...: a mistake in the command line: both stop with an error, the numbers differ (xxhsum 1, texel's `cli` 2)
u() { echo "\$ xxsum $*" >> "$out"; "$X" "$@" > "$work/u.out" 2>/dev/null; local rc=$?; cat "$work/u.out" >> "$out"; [ $rc != 0 ] && echo "fails" >> "$out" || echo "rc=0" >> "$out"; }
# s COMMAND...: the same with standard input from a fixed text
s() { echo "\$ printf abc | xxsum $*" >> "$out"; printf 'abc' | "$X" "$@" >> "$out" 2>/dev/null; echo "rc=$?" >> "$out"; }

files=(a.txt empty.txt "sp ace.txt" 'back\slash.txt' $'new\nline.txt' big.txt d/f.txt)
for h in "" -H0 -H1 -H3 -H32 -H64; do t $h "${files[@]}"; done
t --tag "${files[@]}"
t --tag -H0 "${files[@]}"
t --tag -H3 "${files[@]}"
for sd in 0 1 7 4294967295 123456789012; do t -s$sd a.txt big.txt; t -H0 -s$sd a.txt; t -H3 -s$sd a.txt big.txt; done
s; s -; s -H3; s --tag -H0
t a.txt nosuchfile.txt
t nosuchfile.txt
t d
u -H5 a.txt
u --nosuchoption a.txt
u -s12x a.txt
u -s18446744073709551616 a.txt

# lists to check
for h in "" -H0 -H3; do for tg in "" --tag; do "$X" $h $tg "${files[@]}" > "list$h$tg.sum" 2>/dev/null; done; done
for f in list*.sum; do t -c "$f"; t -c -q "$f"; t -c --status "$f"; done
printf 'hello!\n' > a.txt
t -c list.sum
t -c --quiet list.sum
t -c --status list.sum
t -c list-H3--tag.sum
printf 'hello\n' > a.txt
mv empty.txt gone.txt
t -c list.sum
t -c --ignore-missing list.sum
t -c --status list.sum
mv gone.txt empty.txt
cp list.sum bad.sum; printf 'garbage line\n0000  \n\nXXH64 (a.txt) = zz\n' >> bad.sum
t -c bad.sum
t E -c --warn bad.sum
t -c --strict bad.sum
t E -c -w --strict bad.sum
printf 'only garbage\n' > junk.sum
t E -c junk.sum
: > nothing.sum
t E -c nothing.sum
t -c nosuchlist.sum
t -c list.sum list-H3.sum
t -c list.sum nosuchlist.sum
printf '%s  a.txt\n' 00000000deadbeef > wrong.sum; t -c wrong.sum
printf '%s  a.txt\n' E4C191D091BD8853 > upper.sum; t -c upper.sum
printf '%s  a.txt\n' e4c191d091bd8853 > one.sum; t -c one.sum
printf 'e4c191d091bd8853 *a.txt\n' > star.sum; t -c star.sum
printf 'XXH64 (a.txt) = e4c191d091bd8853\nXXH32 (a.txt) = 946b5bf9\nXXH3 (a.txt) = 99fc819aaba2462a\n' > mixed.sum; t -c mixed.sum
printf 'e4c191d091bd8853  a.txt\r\n' > crlf.sum; t -c crlf.sum
s -c

# what the reference cannot do (-r, --dups): the answers were worked out by hand and checked against `xxhsum` on the same names (-r), and
# against a collision of XXH32 that was searched for (c1 and c2 differ and hash alike; c3 is a copy of c1)
extra=$work/extra; : > "$extra"
o() { echo "\$ xxsum $*" >> "$extra"; "$X" "$@" >> "$extra" 2>/dev/null; echo "rc=$?" >> "$extra"; }
mkdir -p tree/sub tree/z col
printf 'same content\n' > tree/one.txt; printf 'same content\n' > tree/sub/two.txt; printf 'same content\n' > tree/z/three.txt
printf 'other\n' > tree/sub/other.txt; printf 'abcd' > tree/x1; printf 'abce' > tree/x2; : > tree/e1; : > tree/e2
(ln -s one.txt tree/link.txt 2>/dev/null || true)
printf '\x74\x0a\x95\x23\xa2\xc3\x0b\x71' > col/c1; printf '\x8a\x5a\x90\x34\x04\x23\x3a\x6e' > col/c2; printf '\x74\x0a\x95\x23\xa2\xc3\x0b\x71' > col/c3
o -r tree
o -r --tag -H0 tree
o tree
o -r tree/sub tree/z
o -H0 col/c1 col/c2 col/c3
o --dups -r tree
o --dups -H0 -r col
o --dups -r col
o --dups tree/one.txt tree/sub/two.txt tree/x1
o --dups tree/x1 tree/x2
o --dups -r tree/sub

if [ $record = 1 ]; then
  cp "$out" "$expected"; echo "recorded $(grep -c '^\$' "$out") commands in tests/xxsum/expected.txt"
  [ -n "${EXTRA:-}" ] && cp "$extra" "$root/tests/xxsum/expected_extra.txt" && echo "recorded $(grep -c '^\$' "$extra") commands in tests/xxsum/expected_extra.txt"
  exit 0
fi
bad=0
if [ -n "${XXSUM:-}" ]; then echo "xxsum: a reference was given: only the shared scenarios are compared"; fi
diff -u "$expected" "$out" > "$work/diff.txt" || { head -60 "$work/diff.txt"; bad=1; }
if [ -z "${XXSUM:-}" ]; then diff -u "$root/tests/xxsum/expected_extra.txt" "$extra" > "$work/diff2.txt" || { head -60 "$work/diff2.txt"; bad=1; }; fi
if [ $bad = 0 ]; then echo "xxsum: $(grep -c '^\$' "$out") commands print what xxhsum prints, $(grep -c '^\$' "$extra") more as worked out by hand"; else echo "xxsum: differs"; exit 1; fi
