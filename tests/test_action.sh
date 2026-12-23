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
  findings) printf '%s\n' '{"allFindings":[{"severity":"LOW"},{"severity":"HIGH"}],"filesScanned":11}'; exit 1 ;;
  clean) printf '%s\n' '{"findings":[]}' ;;
  clean-batch) printf '%s\n' '{"allFindings":[],"filesScanned":3}' ;;
  directory)
    printf '%s\n' '{"results":[{"file":"src tree/one.js","findings":[]},{"file":"src tree/nested/two.txt","findings":[{"severity":"CRITICAL","rule":"demo","line":4}]}]}'
    ;;
  full-batch)
    printf '%s\n' '{"results":[{"file":"plain.js","findings":[{"severity":"LOW","type":"demo"}]},{"file":"./-x.py","findings":[]}],"errors":[],"allFindings":[{"severity":"LOW","type":"demo"}],"filesScanned":2}'
    ;;
  redact)
    printf '%s\n' 'ghp_1234567890abcdef1234567890abcdef1234' >&2
    printf '%s\n' '{"findings":[{"severity":"HIGH","type":"GitHub Token","file":"a,b:c%\nfile.js","line":7,"value":"ghp_1234567890abcdef1234567890abcdef1234","context":"prefix ghp_1234567890abcdef1234567890abcdef1234 suffix"},{"severity":"MEDIUM","rule":"PII","match":"12345678"}]}'
    ;;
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
  invalid) printf '%s\n' '{"findings": "ghp_1234567890abcdef1234567890abcdef1234"' ;;
  non-object) printf '%s\n' '[]' ;;
  incomplete) printf '%s\n' '{"allFindings":[],"filesScanned":1}' ;;
  incomplete-results) printf '%s\n' '{"results":[{"findings":[]}],"filesScanned":2}' ;;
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

assert_scan_error() {
  local status=0
  scan "$1" "$2" "$3" > "$test_dir/error-stdout" 2> "$test_dir/error-stderr" || status=$?
  [[ $status == 2 && ! -s $test_dir/scan-output && ! -s $test_dir/error-stdout ]]
  grep -F -- "$4" "$test_dir/error-stderr"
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

scan $'plain.js \t-x.py\n--fail-on=LOW.js' '' clean-batch
assert_invocation plain.js ./-x.py ./--fail-on=LOW.js
assert_outputs 0 NONE
echo 'PASS: explicit paths and clean-scan outputs.'

mkdir -p src
touch -- 'src/one.js' $'src/two words\nline.js' 'src/skipped.txt'
scan 'src/*.js -*.py' '' clean-batch
assert_invocation src/one.js $'src/two words\nline.js' ./-x.py
assert_outputs 0 NONE
assert_scan_error 'src/*.js missing/*.js' '' clean 'Spidercob DLP requested path does not exist'
echo 'PASS: explicit globs expand, unmatched patterns fail, and leading hyphens are normalized.'

touch -- '[a].js' a.js b.js
ln -s -- missing.js '[b].js'
scan '[a].js' '' clean
assert_invocation '[a].js'
assert_scan_error '[b].js' '' clean 'Spidercob DLP requested path does not exist'
echo 'PASS: literal files take precedence over glob matches, and dangling symlinks fail.'

touch -- 'clean file.txt'
scan 'clean file.txt' '' clean
assert_invocation 'clean file.txt'
assert_outputs 0 NONE
assert_scan_error 'plain.js missing.txt' '' clean 'missing.txt'
echo 'PASS: explicit paths containing spaces stay literal, and a missing file fails a mixed request.'

mkdir -p -- 'src tree/nested/.git' 'src tree/node_modules'
touch -- 'src tree/one.js' 'src tree/nested/two.txt' 'src tree/nested/.git/ignored.txt' 'src tree/node_modules/ignored.js'
status=0
scan 'src tree' '' directory > "$test_dir/directory-stdout" || status=$?
[[ $status == 1 ]]
cmp <(sort -z "$SCANNER_ARGV") <(printf '%s\0' --json --fail-on=MEDIUM --track=sentinel --secrets-only 'src tree/one.js' 'src tree/nested/two.txt' | sort -z)
assert_outputs 1 CRITICAL
grep -Fx '::error file=src tree/nested/two.txt,line=4::CRITICAL demo: ****' "$test_dir/directory-stdout"
mkdir -p -- 'empty tree'
scan 'empty tree' '' clean
assert_outputs 0 NONE
ln -s -- 'src tree' 'linked tree'
assert_scan_error 'linked tree' '' clean 'Spidercob DLP expected a regular file, not a directory'
assert_scan_error 'linked tree/' '' clean 'Spidercob DLP expected a regular file, not a directory'
echo 'PASS: a symlinked directory with a trailing slash fails without clean outputs.'
echo 'PASS: directories scan nested regular files, skip .git and node_modules, and apply the threshold to result-level findings.'

for directory in '!' '('; do
  mkdir -- "$directory"
  touch -- "$directory/input.txt"
  scan "$directory/" '' clean
  assert_invocation "./$directory/input.txt"
  assert_outputs 0 NONE
done
echo 'PASS: directory names that look like find operators scan with a trailing slash.'

scan 'plain.js -x.py' '' full-batch > "$test_dir/full-batch-stdout"
assert_invocation plain.js ./-x.py
assert_outputs 1 LOW
grep -Fx '::warning file=plain.js::LOW demo: ****' "$test_dir/full-batch-stdout"
echo 'PASS: the complete batch schema keeps file locations without counting findings twice.'

status=0
scan plain.js '' redact > "$test_dir/redact-stdout" 2> "$test_dir/redact-stderr" || status=$?
[[ $status == 1 && ! -s $test_dir/redact-stderr ]]
assert_invocation plain.js
assert_outputs 2 HIGH
if grep -Eq 'ghp_1234567890abcdef1234567890abcdef1234|12345678|prefix' "$test_dir/redact-stdout" "$test_dir/redact-stderr" "$test_dir/scan-output"; then
  echo 'FAIL: unmasked finding data.' >&2
  exit 1
fi
grep -Fx '::error file=a%2Cb%3Ac%25%0Afile.js,line=7::HIGH GitHub Token: gh****34' "$test_dir/redact-stdout"
grep -Fx '::warning file=plain.js::MEDIUM PII: ****' "$test_dir/redact-stdout"
echo 'PASS: single-file findings emit only escaped metadata and masked previews.'

assert_scan_error plain.js '' invalid 'Spidercob DLP scanner returned invalid JSON.'
if grep -Fq 'ghp_1234567890abcdef1234567890abcdef1234' "$test_dir/error-stderr"; then
  echo 'FAIL: invalid scanner data leaked in its diagnostic.' >&2
  exit 1
fi
assert_scan_error plain.js '' non-object 'Spidercob DLP scanner returned an invalid result.'
assert_scan_error 'plain.js -x.py' '' incomplete 'Spidercob DLP scanner did not scan every requested file.'
assert_scan_error 'plain.js -x.py' '' incomplete-results 'Spidercob DLP scanner did not scan every requested file.'
echo 'PASS: invalid scanner payloads and incomplete result counts fail without clean outputs.'

scan plain.js '' large > "$test_dir/large-stdout"
assert_invocation plain.js
assert_outputs 5000 LOW
echo 'PASS: large JSON output from an immediately exiting CLI is complete and cleaned up.'

status=0
scan 'plain.js -x.py' '' batch-error > "$test_dir/batch-stdout" 2> "$test_dir/batch-stderr" || status=$?
[[ $status == 2 && ! -s $test_dir/scan-output && ! -s $test_dir/batch-stdout ]]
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
assert_scan_error '' "$changed" error 'Spidercob DLP scanner failed (exit 2).'
[[ ! -e $changed ]]
assert_invocation "${files[0]}" ./--fail-on=LOW.js ./-x.py "${files[@]:3}"
echo 'PASS: scanner errors fail the action and still clean up.'

git rm -q -- plain.js
git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm 'delete previously scanned file'
rm -- "$test_dir/changed-output"
changed=$(detect "$(git rev-parse HEAD)")
cmp "$changed" <(printf '%s\0' "${files[@]:0:8}" "${files[@]:9}")
echo 'PASS: deleted files are excluded from changed-file detection.'

ln -s -- ignored.md 'type-changed.txt'
git add -- 'type-changed.txt'
git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm 'add symlink'
base=$(git rev-parse HEAD)
rm -- 'type-changed.txt'
touch -- 'type-changed.txt'
git add -- 'type-changed.txt'
git -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm 'replace symlink with regular file'
rm -- "$test_dir/changed-output"
changed=$(detect "$(git rev-parse HEAD)")
cmp "$changed" <(printf '%s\0' 'type-changed.txt')
echo 'PASS: symlink-to-regular-file type changes are included in changed-file detection.'
