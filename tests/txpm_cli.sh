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
grep -q 'no package index yet' "$work/o8" || bad "no explanation: $(cat "$work/o8")"
cmp -s package.yaml "$work/yaml1" || bad "a refused install changed package.yaml"
# remove
$X remove fmt1 > "$work/o9" 2>&1 || bad "remove failed: $(cat "$work/o9")"
grep -q 'fmt1' package.yaml && bad "remove left the entry"
grep -q '^# my dependencies$' package.yaml || bad "remove lost a comment"
$X remove fmt1 > "$work/o10" 2>&1 && bad "removing twice worked"
[ $fail = 0 ] && echo "txpm_cli ok"
exit $fail
