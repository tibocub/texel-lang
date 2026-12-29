#!/bin/sh
# The txpm command line end to end: install two versions of one package from folders, compile a program against the name table it writes, then the
# lock's rules (a source that changed under its version is refused, `--relock` accepts it), `--dry-run` leaves package.yaml alone, `remove`, `list`, `check`.
cd "$(dirname "$0")/.."
T=${TEXELC:-build/texelc}
here=$(pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail=0
bad() { echo "txpm_cli: $1"; fail=1; }
$T build -O 0 apps/txpm/txpm.texel -o "$work/txpm" > "$work/build.log" 2>&1 || { cat "$work/build.log"; exit 1; }
X="$work/txpm"
export TXPM_HOME="$work/home"
w="$work/w"; mkdir -p "$w/fmt1" "$w/fmt2" "$w/logger" "$w/app"
for v in 1 2; do
  printf 'name: fmt\nversion: "%s.0.0"\n' $v > "$w/fmt$v/package.yaml"
  printf 'fn style(s: str): str = "[%s]" + s\n' $v > "$w/fmt$v/fmt.texel"
done
printf 'name: logger\nversion: "1.4.0"\nrequires:\n  fmt:\n    package: fmt\n    from: ../fmt2\n' > "$w/logger/package.yaml"
printf 'import fmt\nfn log(s: str): str = fmt.style(s)\n' > "$w/logger/logger.texel"
printf 'name: app\nversion: "0.1.0"\nkind: app\n\n# my dependencies\nrequires:\n' > "$w/app/package.yaml"
printf 'import logger\nimport fmt1\n\nfn main()\n  print(logger.log("a") + " " + fmt1.style("b"))\n' > "$w/app/main.texel"
cd "$w/app"
$X install logger@1.2 --from ../logger > "$work/o1" 2>&1 || bad "install logger failed: $(cat "$work/o1")"
$X install fmt --as fmt1 --from ../fmt1 --pin > "$work/o2" 2>&1 || bad "install fmt failed: $(cat "$work/o2")"
grep -q '^# my dependencies$' package.yaml || bad "a comment of package.yaml was lost"
grep -q 'version: ">= 1.2"' package.yaml || bad "package.yaml has no >= 1.2: $(cat package.yaml)"
grep -q 'update: pin' package.yaml || bad "package.yaml has no policy"
got=$("$here/$T" run main.texel 2>&1)
[ "$got" = "[2]a [1]b" ] || bad "the program printed: $got"
grep -q "$work" package.lock && bad "package.lock holds a path of this machine"
cp package.lock "$work/lock1"
$X install > "$work/o3" 2>&1; grep -q 'nothing changed' "$work/o3" || bad "a second install changed something: $(cat "$work/o3")"
cmp -s package.lock "$work/lock1" || bad "the lock is not stable"
[ "$($X list | head -2 | tr '\n' ' ')" = "logger = logger 1.4.0 fmt1 = fmt 1.0.0 " ] || bad "list: $($X list)"
$X check > "$work/o4" 2>&1 && grep -q '^ok: 3 packages' "$work/o4" || bad "check: $(cat "$work/o4")"
# a source that changed under the same version
printf 'fn style(s: str): str = "<1>" + s\n' > "$w/fmt1/fmt.texel"
$X install > "$work/o5" 2>&1 && bad "a changed source was accepted"
grep -q 'not the ones in the lock' "$work/o5" || bad "no explanation for the changed source: $(cat "$work/o5")"
cmp -s package.lock "$work/lock1" || bad "a refused install changed the lock"
$X install --relock > "$work/o6" 2>&1 || bad "--relock failed: $(cat "$work/o6")"
cmp -s package.lock "$work/lock1" && bad "--relock did not change the lock"
# a dry run changes nothing, not even package.yaml
cp package.yaml "$work/yaml1"; cp package.lock "$work/lock2"
$X install fmt --as fmt3 --from ../fmt1 -n > "$work/o7" 2>&1 || bad "dry run failed: $(cat "$work/o7")"
cmp -s package.yaml "$work/yaml1" || bad "a dry run changed package.yaml"
cmp -s package.lock "$work/lock2" || bad "a dry run changed the lock"
# no source, no index
$X install nothing > "$work/o8" 2>&1 && bad "an install with no source was accepted"
grep -q 'say where it is' "$work/o8" || bad "no explanation: $(cat "$work/o8")"
cmp -s package.yaml "$work/yaml1" || bad "a refused install changed package.yaml"
# remove
$X remove fmt1 > "$work/o9" 2>&1 || bad "remove failed: $(cat "$work/o9")"
grep -q 'fmt1' package.yaml && bad "remove left the entry"
grep -q '^# my dependencies$' package.yaml || bad "remove lost a comment"
$X remove fmt1 > "$work/o10" 2>&1 && bad "removing twice worked"
# lint and publish are dry runs: a record on stdout, nothing written, checks that refuse what should not be published
mkdir "$work/pub" && printf 'name: logger\nversion: "1.2.0"\nkind: lib\nrequires:\n  fmt: fmt >= 1.0\n' > "$work/pub/package.yaml" && printf 'fn x(): int = 1\n' > "$work/pub/logger.texel"
$X -C "$work/pub" lint --owner sw4gm4n > "$work/l1" 2>&1 || bad "lint failed: $(cat "$work/l1")"
grep -q '^ok: sw4gm4n/logger 1.2.0, 2 files' "$work/l1" || bad "lint output: $(cat "$work/l1")"
$X -C "$work/pub" publish --owner sw4gm4n > "$work/p1" 2>&1 || bad "publish failed: $(cat "$work/p1")"
head -1 "$work/p1" | grep -q '^{"event":"publish","owner":"sw4gm4n","name":"logger","version":"1.2.0","tree":"[0-9a-f]\{64\}"' || bad "publish record: $(head -1 "$work/p1")"
grep -q 'nothing was sent' "$work/p1" || bad "publish did not say it is a dry run"
[ "$(ls -A "$work/pub" | tr '\n' ' ')" = "logger.texel package.yaml " ] || bad "publish wrote into the package: $(ls -A "$work/pub")"
$X -C "$work/pub" lint --owner Bad > "$work/l2" 2>&1 && bad "a bad owner was accepted"
printf 'name: std\nversion: "1.0.0"\nkind: lib\n' > "$work/pub/package.yaml"
$X -C "$work/pub" lint --owner sw4gm4n > "$work/l3" 2>&1 && bad "a reserved name was accepted"
grep -q 'reserved' "$work/l3" || bad "no explanation: $(cat "$work/l3")"
printf 'name: logger\nversion: "1.2.0"\nkind: lib\nrequires:\n  fmt: fmt\n' > "$work/pub/package.yaml"
$X -C "$work/pub" lint --owner sw4gm4n > "$work/l4" 2>&1 && bad "a library with a bare dependency was accepted"
grep -q 'no version' "$work/l4" || bad "no explanation: $(cat "$work/l4")"
# an index of your own: keygen, publish --to, install by name, a clone that installs from the lock, and what is refused
cd "$work"
$X keygen "$work/key" > "$work/k1" 2>&1 || bad "keygen failed: $(cat "$work/k1")"
pubkey=$(sed -n 's/^public key: //p' "$work/k1")
[ ${#pubkey} = 64 ] || bad "keygen printed no public key: $(cat "$work/k1")"
[ -f "$work/key" ] && [ "$(wc -c < "$work/key")" = 129 ] || bad "keygen wrote no key file"
$X keygen "$work/key" > "$work/k2" 2>&1 && bad "keygen overwrote a key"
mkdir -p "$work/p/fmt" "$work/p/logger" "$work/p/fmt2"
printf 'name: fmt\nversion: "1.0.0"\nkind: lib\n' > "$work/p/fmt/package.yaml"; printf 'fn style(s: str): str = "<1>" + s\n' > "$work/p/fmt/fmt.texel"
printf 'name: fmt\nversion: "1.1.0"\nkind: lib\n' > "$work/p/fmt2/package.yaml"; printf 'fn style(s: str): str = "<1.1>" + s\n' > "$work/p/fmt2/fmt.texel"
printf 'name: logger\nversion: "1.0.0"\nkind: lib\nrequires:\n  fmt: acme/fmt >= 1.0 < 2\n' > "$work/p/logger/package.yaml"
printf 'import fmt\nfn log(s: str): str = fmt.style(s)\n' > "$work/p/logger/logger.texel"
for pkg in fmt logger fmt2; do
  $X -C "$work/p/$pkg" publish --owner acme --to "$work/idx" --secret-file "$work/key" > "$work/pub-$pkg" 2>&1 || bad "publish $pkg failed: $(cat "$work/pub-$pkg")"
done
grep -q 'index serial 3' "$work/pub-fmt2" || bad "serial: $(cat "$work/pub-fmt2")"
$X -C "$work/p/fmt" publish --owner mallory --to "$work/idx" --secret-file "$work/key" > "$work/pub-x" 2>&1 && bad "a second owner took the name"
grep -q 'belongs to' "$work/pub-x" || bad "no explanation for the name: $(cat "$work/pub-x")"
mkdir -p "$work/c1" && printf 'name: client\nversion: "0.1.0"\nkind: app\nrequires:\n' > "$work/c1/package.yaml" && printf 'import logger\n\nfn main()\n  print(logger.log("x"))\n' > "$work/c1/main.texel"
export TXPM_INDEX="file://$work/idx" TXPM_INDEX_KEY="$pubkey"
$X -C "$work/c1" install acme/logger > "$work/i1" 2>&1 || bad "install from the index failed: $(cat "$work/i1")"
grep -q 'package: acme/logger' "$work/c1/package.yaml" || bad "package.yaml: $(cat "$work/c1/package.yaml")"
grep -q 'owner: acme' "$work/c1/package.lock" || bad "the lock has no owner: $(cat "$work/c1/package.lock")"
got=$("$here/$T" run "$work/c1/main.texel" 2>&1)
[ "$got" = "<1.1>x" ] || bad "the program printed: $got"
# a clone: package.yaml and package.lock, an empty store, an index that is gone: the lock's versions install from the index, so first with the index
cp "$work/c1/package.lock" "$work/lock-c1"
mkdir -p "$work/c2" && cp "$work/c1/package.yaml" "$work/c1/package.lock" "$work/c1/main.texel" "$work/c2/"
TXPM_HOME="$work/home2" $X -C "$work/c2" install > "$work/i2" 2>&1 || bad "a clone could not install: $(cat "$work/i2")"
cmp -s "$work/c2/package.lock" "$work/lock-c1" || bad "a clone changed the lock"
# the same clone offline: the store is already full, so nothing is asked
TXPM_INDEX="file://$work/nowhere" TXPM_HOME="$work/home2" $X -C "$work/c2" install > "$work/i3" 2>&1 || bad "an offline install failed: $(cat "$work/i3")"
# the wrong key, and a name with no owner
TXPM_INDEX_KEY=$(printf '%064d' 7) TXPM_HOME="$work/home3" $X -C "$work/c2" install > "$work/i4" 2>&1 && bad "an index with the wrong key was accepted"
grep -q 'signature' "$work/i4" || bad "no explanation for the key: $(cat "$work/i4")"
$X -C "$work/c1" install fmt > "$work/i5" 2>&1 && bad "a name without an owner was accepted"
grep -q 'owner/name' "$work/i5" || bad "no explanation: $(cat "$work/i5")"
# outdated, upgrade, info, search: logger 1.0.0 is locked (no constraint: notify); 1.1.0 and a new major 2.0.0 appear
pub() { printf 'name: %s\nversion: "%s"\nkind: lib\ndescription: %s\n%b' "$2" "$3" "$4" "$5" > "$work/p/$1/package.yaml"; $X -C "$work/p/$1" publish --owner acme --to "$work/idx" --secret-file "$work/key" > "$work/pub-$2-$3" 2>&1 || bad "publish $2 $3 failed: $(cat "$work/pub-$2-$3")"; }
pub logger logger 1.1.0 "logs a line" 'requires:\n  fmt: acme/fmt >= 1.0 < 2\n'
pub logger logger 2.0.0 "logs a line" 'requires:\n  fmt: acme/fmt >= 1.0 < 2\n'
$X -C "$work/c1" outdated > "$work/u1" 2>&1 || bad "outdated failed: $(cat "$work/u1")"
grep -q 'logger  acme/logger  1.0.0 -> 2.0.0  \[notify\]  (new major)' "$work/u1" || bad "outdated: $(cat "$work/u1")"
cp "$work/c1/package.lock" "$work/lock-before"
$X -C "$work/c1" upgrade > "$work/u2" 2>&1 || bad "upgrade failed: $(cat "$work/u2")"
grep -q 'nothing to upgrade' "$work/u2" || bad "upgrade with no follow entries: $(cat "$work/u2")"
cmp -s "$work/c1/package.lock" "$work/lock-before" || bad "an upgrade of nothing changed the lock"
$X -C "$work/c1" upgrade -n logger > "$work/u3" 2>&1 || bad "dry upgrade failed: $(cat "$work/u3")"
grep -q '+ logger 2.0.0' "$work/u3" || bad "dry upgrade plan: $(cat "$work/u3")"
cmp -s "$work/c1/package.lock" "$work/lock-before" || bad "a dry upgrade changed the lock"
$X -C "$work/c1" upgrade logger > "$work/u4" 2>&1 || bad "upgrade logger failed: $(cat "$work/u4")"
grep -q 'logger' "$work/c1/package.lock" && grep -q 'version: "2.0.0"' "$work/c1/package.lock" || bad "logger 2.0.0 is not in the lock: $(cat "$work/c1/package.lock")"
$X -C "$work/c1" outdated > "$work/u5" 2>&1; grep -q 'up to date' "$work/u5" || bad "outdated after upgrading: $(cat "$work/u5")"
$X -C "$work/c1" upgrade nosuch > "$work/u6" 2>&1 && bad "upgrading a name that is not there worked"
# follow takes new versions inside its constraint, and says what is outside
$X -C "$work/c1" install acme/fmt@1.0 --as fmtf --follow > "$work/u7" 2>&1 || bad "install --follow failed: $(cat "$work/u7")"
pub fmt fmt 1.2.0 "formats text" ''
pub fmt fmt 2.0.0 "formats text" ''
$X -C "$work/c1" outdated > "$work/u8" 2>&1
grep -q 'fmtf  acme/fmt  1.1.0 -> 1.2.0  \[follow\]  (2.0.0 is outside the constraint)' "$work/u8" || bad "follow line: $(cat "$work/u8")"
$X -C "$work/c1" upgrade > "$work/u9" 2>&1 || bad "upgrade (follow) failed: $(cat "$work/u9")"
grep -q 'version: "1.2.0"' "$work/c1/package.lock" || bad "follow did not take 1.2.0: $(cat "$work/c1/package.lock")"
$X info acme/fmt > "$work/n1" 2>&1 || bad "info failed: $(cat "$work/n1")"
grep -q 'newest: 2.0.0' "$work/n1" && grep -q 'versions: 1.0.0, 1.1.0, 1.2.0, 2.0.0' "$work/n1" || bad "info: $(cat "$work/n1")"
$X info fmt > "$work/n2" 2>&1 && bad "info with no owner worked"
$X search format > "$work/s1" 2>&1 || bad "search failed: $(cat "$work/s1")"
grep -q '^acme/fmt  formats text$' "$work/s1" && ! grep -q logger "$work/s1" || bad "search: $(cat "$work/s1")"
$X search zzz > "$work/s2" 2>&1; grep -q 'no package matches' "$work/s2" || bad "search for nothing: $(cat "$work/s2")"
# why, world and gc
$X -C "$work/c1" why fmt > "$work/w1" 2>&1 || bad "why failed: $(cat "$work/w1")"
grep -q '^fmt 1.2.0$' "$work/w1" && grep -q '  client > logger 2.0.0 > fmt 1.2.0' "$work/w1" || bad "why fmt: $(cat "$work/w1")"
$X -C "$work/c1" why fmtf > "$work/w2" 2>&1; grep -q 'you asked for it' "$work/w2" || bad "why fmtf: $(cat "$work/w2")"
$X -C "$work/c1" why nothing > "$work/w3" 2>&1 && bad "why of a package that is not there worked"
$X -C "$work/c1" world > "$work/w4" 2>&1 || bad "world failed: $(cat "$work/w4")"
grep -q '^logger  acme/logger  2.0.0  \[notify\]$' "$work/w4" && grep -q '^fmtf  acme/fmt  1.2.0  \[follow\]$' "$work/w4" || bad "world: $(cat "$work/w4")"
$X gc -n > "$work/g1" 2>&1 || bad "gc -n failed: $(cat "$work/g1")"
grep -q 'logger 1.0.0' "$work/g1" && grep -q 'dry run' "$work/g1" || bad "gc plan should offer the old logger: $(cat "$work/g1")"
grep -q 'logger 2.0.0' "$work/g1" && bad "gc offered a package that is in use"
n_before=$(ls "$TXPM_HOME/store" | wc -l)
$X gc -n > /dev/null 2>&1; [ "$(ls "$TXPM_HOME/store" | wc -l)" = "$n_before" ] || bad "gc -n removed something"
$X gc > "$work/g2" 2>&1 || bad "gc failed: $(cat "$work/g2")"
[ "$(ls "$TXPM_HOME/store" | wc -l)" -lt "$n_before" ] || bad "gc removed nothing"
$X -C "$work/c1" check > "$work/g3" 2>&1 || bad "check after gc: $(cat "$work/g3")"
got=$("$here/$T" run "$work/c1/main.texel" 2>&1); [ "$got" = "<1>x" ] || bad "the project no longer builds after gc: $got"
$X gc > "$work/g5" 2>&1; grep -q 'nothing to remove' "$work/g5" || bad "a second gc: $(cat "$work/g5")"
# programs: install -g makes a launcher that runs from anywhere; a library or a foreign file is refused; remove -g takes the launcher away
mkdir -p "$work/tool" "$work/libpkg" "$work/gbin"
printf 'name: hello\nversion: "1.0.0"\nkind: app\nentry: main.texel\n' > "$work/tool/package.yaml"
printf 'import helper\nfn main()\n  print("hello #{helper.name()}")\n' > "$work/tool/main.texel"
printf 'fn name(): str = "world"\n' > "$work/tool/helper.texel"
printf 'name: strs\nversion: "1.0.0"\nkind: lib\nentry: strs.texel\n' > "$work/libpkg/package.yaml"
printf 'fn up(s: str): str = s\n' > "$work/libpkg/strs.texel"
export TXPM_BIN="$work/gbin" TXPM_TEXELC="$here/$T"
$X install -g hello --from "$work/tool" > "$work/h1" 2>&1 || bad "install -g failed: $(cat "$work/h1")"
grep -q "launcher: $work/gbin/hello" "$work/h1" || bad "no launcher reported: $(cat "$work/h1")"
# the launchers run `texelc run --jit`: they need libtcc, which a fresh checkout does not have
printf 'fn main()\n  print(1)\n' > "$work/jit.texel"
if "$here/$T" run --jit "$work/jit.texel" > /dev/null 2>&1; then jit=1; else jit=0; echo "txpm_cli: launchers not run (no libtcc)"; fi
got=$(cd / && "$work/gbin/hello" 2>&1); [ $jit = 0 ] || [ "$got" = "hello world" ] || bad "the launcher printed: $got"
$X world -g 2>&1 | grep -q '^hello  from .*  1.0.0  \[follow\]$' || bad "world -g: $($X world -g 2>&1)"
$X install -g strs --from "$work/libpkg" > "$work/h2" 2>&1 && bad "a library was installed as a program"
grep -q 'is a library' "$work/h2" || bad "no word about the library: $(cat "$work/h2")"
grep -q strs "$TXPM_HOME/world/package.yaml" && bad "the failed install stayed in the world's package.yaml"
printf '#!/bin/sh\necho mine\n' > "$work/gbin/other"
mkdir -p "$work/tool2"; printf 'name: other\nversion: "1.0.0"\nkind: app\nentry: main.texel\n' > "$work/tool2/package.yaml"; printf 'fn main()\n  print(1)\n' > "$work/tool2/main.texel"
$X install -g other --from "$work/tool2" > "$work/h3" 2>&1 && bad "a foreign file was overwritten"
grep -q 'not a txpm launcher' "$work/h3" || bad "no word about the foreign file: $(cat "$work/h3")"
[ "$(tail -1 "$work/gbin/other")" = "echo mine" ] || bad "the foreign file changed"
$X install -g other --as other2 --from "$work/tool2" > "$work/h4" 2>&1 || bad "install under another name failed: $(cat "$work/h4")"
[ $jit = 0 ] || [ "$("$work/gbin/other2" 2>&1)" = "1" ] || bad "the second launcher printed: $("$work/gbin/other2" 2>&1)"
$X remove -g hello > "$work/h5" 2>&1 || bad "remove -g failed: $(cat "$work/h5")"
[ -e "$work/gbin/hello" ] && bad "the launcher stayed after remove -g"
[ -e "$work/gbin/other2" ] || bad "removing one program took another's launcher"
$X gc > "$work/h6" 2>&1 || bad "gc with a world: $(cat "$work/h6")"
[ $jit = 0 ] || [ "$("$work/gbin/other2" 2>&1)" = "1" ] || bad "gc broke an installed program"
[ -d "$TXPM_HOME/store" ] && ls "$TXPM_HOME/store" | grep -q -- '-other-1.0.0$' || bad "gc removed an installed program from the store"
unset TXPM_BIN TXPM_TEXELC
unset TXPM_INDEX TXPM_INDEX_KEY
[ $fail = 0 ] && echo "txpm_cli ok"
exit $fail
