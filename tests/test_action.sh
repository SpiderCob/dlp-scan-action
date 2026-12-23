#!/usr/bin/env bash
set -euo pipefail

action_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT

python3 - "$action_dir/action.yml" "$test_dir" <<'PY'
import sys
from pathlib import Path

import yaml

action = yaml.safe_load(Path(sys.argv[1]).read_text())
for step in action["runs"]["steps"]:
    script = step["run"]
    assert '${{' not in script, step["id"]
    (Path(sys.argv[2]) / (step["id"] + ".sh")).write_text(script)
PY

export RUNNER_TEMP="$test_dir/runner temp"
export SCANNER_ARGV="$test_dir/argv"
export NPM_PREFIX="$test_dir/npm-prefix"
export MOCK_SCANNER="$test_dir/scanner"
export WORKSPACE="$test_dir/workspace"
mkdir -p -- "$RUNNER_TEMP" "$test_dir/bin" "$WORKSPACE"

cat > "$test_dir/bin/npm" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $# == 6 && $1 == install && $2 == --prefix && $4 == --no-save ]]
[[ $5 == --ignore-scripts && $6 == spidercob-dlp@1.0.0 ]]
[[ $3 == "$RUNNER_TEMP"/spidercob-scanner.* && $PWD == "$3" ]]
[[ -z ${SPIDERCOB_TOKEN+x} ]]
printf '%s\n' "$3" > "$NPM_PREFIX"
mkdir -p -- "$3/node_modules/.bin"
cp -- "$MOCK_SCANNER" "$3/node_modules/.bin/spidercob-dlp"
chmod +x -- "$3/node_modules/.bin/spidercob-dlp"
SH
chmod +x -- "$test_dir/bin/npm"
export PATH="$test_dir/bin:$PATH"

cat > "$MOCK_SCANNER" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ $PWD == "$WORKSPACE" && $SPIDERCOB_TOKEN == test-token ]]
printf '%s\0' "$@" > "$SCANNER_ARGV"
case "$SCANNER_MODE" in
  findings) printf '%s\n' '{"allFindings":[{"severity":"LOW"},{"severity":"HIGH"}]}'; exit 1 ;;
  clean) printf '%s\n' '{"findings":[]}' ;;
  large)
    [[ -f /dev/fd/1 ]]
    exec node -e '
      const findings = Array.from({ length: 5000 }, () => ({ severity: "LOW", description: "x".repeat(256) }));
      console.log(JSON.stringify({ findings }));
      process.exit(0);
    '
    ;;
  error) printf '%s\n' '{"error":"Scanner error."}'; exit 2 ;;
  batch-error)
    printf '%s\n' '{"results":[{"findings":[]}],"errors":[{"file":"-x.py","error":"Scan failed"}],"allFindings":[],"hasFindings":false,"filesScanned":2}'
    ;;
esac
SH

cd -- "$WORKSPACE"
git init -q
git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false \
  commit --allow-empty -qm 'base'
base=$(git rev-parse HEAD)

mkdir -p node_modules/.bin
cat > node_modules/.bin/spidercob-dlp <<'SH'
#!/usr/bin/env bash
touch -- "$WORKSPACE/repo-scanner-ran"
exit 99
SH
chmod +x node_modules/.bin/spidercob-dlp

files=(
  '$(filename-marker).js'
  '--fail-on=LOW.js'
  '-x.py'
  '`filename-marker`.ts'
  'double"quote.js'
  $'line\nbreak.js'
  'literal*.js'
  'literal-match.js'
  'plain.js'
  "single'quote.py"
  'with spaces.txt'
)
touch -- "${files[@]}" ignored.md
git add -- "${files[@]}" ignored.md node_modules/.bin/spidercob-dlp
git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false \
  commit -qm 'head'
head=$(git rev-parse HEAD)

detect() {
  GITHUB_OUTPUT="$test_dir/changed-output" EVENT_NAME=pull_request PR_BASE="$base" PR_HEAD="$1" \
    bash --noprofile --norc -eo pipefail "$test_dir/changed.sh"
  sed -n 's/^files=//p' "$test_dir/changed-output"
}

scan() {
  : > "$test_dir/scan-output"
  GITHUB_OUTPUT="$test_dir/scan-output" INPUT_PATHS="$1" CHANGED_FILES="$2" \
    FAIL_ON=MEDIUM TRACK=sentinel SECRETS_ONLY=true SPIDERCOB_TOKEN=test-token SCANNER_MODE="$3" \
    bash --noprofile --norc -eo pipefail "$test_dir/scan.sh"
}

assert_invocation() {
  cmp "$SCANNER_ARGV" <(printf '%s\0' --json --fail-on=MEDIUM --track=sentinel --secrets-only "$@")
  [[ ! -e repo-scanner-ran && ! -e $(< "$NPM_PREFIX") ]]
  ! compgen -G "$RUNNER_TEMP/spidercob-output.*" > /dev/null
}

assert_outputs() {
  diff -u <(printf 'findings_count=%s\nhighest_severity=%s\n' "$1" "$2") "$test_dir/scan-output"
}

changed=$(detect "$head")
cmp "$changed" <(printf '%s\0' "${files[@]}")
status=0
scan '' "$changed" findings || status=$?
[[ $status == 1 ]]
assert_invocation "${files[0]}" ./--fail-on=LOW.js ./-x.py "${files[@]:3}"
assert_outputs 2 HIGH
[[ ! -e $changed ]]
echo 'PASS: PR filenames remain literal arguments; repository scanner is not executed.'

scan $'plain.js \t-x.py\n--fail-on=LOW.js' '' clean
assert_invocation plain.js ./-x.py ./--fail-on=LOW.js
assert_outputs 0 NONE
echo 'PASS: explicit paths and clean-scan outputs.'

mkdir -p src
touch -- 'src/one.js' $'src/two words\nline.js' 'src/skipped.txt'
scan 'src/*.js -*.py missing/*.js' '' clean
assert_invocation src/one.js $'src/two words\nline.js' ./-x.py 'missing/*.js'
assert_outputs 0 NONE
echo 'PASS: explicit globs expand, unmatched patterns stay literal, and leading hyphens are normalized.'

touch -- '[a].js' a.js b.js
ln -s -- missing.js '[b].js'
scan '[a].js' '' clean
assert_invocation '[a].js'
scan '[b].js' '' clean
assert_invocation '[b].js'
echo 'PASS: literal files and dangling symlinks take precedence over glob matches.'

scan plain.js '' large
assert_invocation plain.js
assert_outputs 5000 LOW
echo 'PASS: large JSON output from an immediately exiting CLI is complete and cleaned up.'

status=0
scan 'plain.js -x.py' '' batch-error > "$test_dir/batch-stdout" 2> "$test_dir/batch-stderr" || status=$?
[[ $status == 1 && ! -s $test_dir/scan-output && ! -s $test_dir/batch-stdout ]]
grep -Fx 'Spidercob DLP scanner failed to scan 1 file(s).' "$test_dir/batch-stderr"
assert_invocation plain.js ./-x.py
echo 'PASS: a successful CLI exit with a batch file error fails without reporting a clean scan.'

rm -- "$NPM_PREFIX" "$SCANNER_ARGV"
rm -- "$test_dir/changed-output"
changed=$(detect "$base")
[[ -f $changed && ! -s $changed ]]
scan '' "$changed" clean
assert_outputs 0 NONE
[[ ! -e $changed && ! -e $NPM_PREFIX && ! -e $SCANNER_ARGV ]]
echo 'PASS: no changed files skips installation and scanning.'

rm -- "$test_dir/changed-output"
changed=$(detect "$head")
status=0
scan '' "$changed" error || status=$?
[[ $status == 1 && ! -e $changed ]]
assert_invocation "${files[0]}" ./--fail-on=LOW.js ./-x.py "${files[@]:3}"
assert_outputs 0 NONE
echo 'PASS: scanner errors fail the action and still clean up.'
