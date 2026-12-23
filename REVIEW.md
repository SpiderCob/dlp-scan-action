# Code Review Guidelines — SpiderCob/dlp-scan-action

Shared SpiderCob baseline and repository-specific checklist for reviewing pull requests (especially bot-authored PRs) before merge.

## 1. Correctness and Scope
- Verify the change solves the stated problem without unrelated edits, dead code, or debug artifacts.
- Check edge cases, error handling, nil/None handling, timeouts, and concurrency safety.
- Confirm backwards compatibility for public APIs, CLI flags, config schemas, and GitHub Action inputs/outputs.

## 2. Security and Secrets (SpiderCob Standard)
- No hardcoded secrets, tokens, API keys, credentials, or real PII in code, tests, or fixtures.
- Validate untrusted inputs, file paths, shell arguments, and regexes (check for ReDoS on pattern scanners).
- Review new or updated dependencies for necessity, version pinning, and known vulnerabilities.
- Check permissions, least privilege (especially GitHub Actions `permissions:`), and safe defaults.

## 3. Tests and Verification
- New behavior and bug fixes have targeted unit/integration tests covering both happy paths and failure cases.
- Existing test suites, linters, type checks, and builds pass without skipped or weakened assertions.
- Check for false-positive or false-negative regressions on DLP/CVE/security scanning rules.

## 4. Maintainability and Documentation
- Keep functions small, clear, and consistent with repo conventions.
- Update README, setup docs, config examples, or changelogs when user-facing behavior changes.

## 5. Repo-Specific Checks (`dlp-scan-action`)

### Action Contract & Structure
- This repository is a GitHub Composite Action (`action.yml`) wrapping the `spidercob-dlp` CLI, with docs in `README.md` and shell tests in `tests/test_action.sh`.
- Preserve backwards compatibility for `action.yml` inputs (`token`, `paths`, `fail-on`, `track`, `secrets-only`) and outputs (`findings-count`, `highest-severity`), and keep `README.md` in sync when defaults or behaviors change.

### GitHub Actions & Bash Safety
- Never interpolate `${{ ... }}` expressions directly inside `run:` scripts; pass all inputs and GitHub context values through step `env:` bindings (verified by `tests/test_action.sh`).
- Keep changed-file detection NUL-delimited (`git diff --name-only -z`) and preserve safe path handling:
  - Normalize leading hyphens (`./$path`) to prevent CLI option injection.
  - Keep literal paths and dangling symlinks taking precedence over glob expansion (`[ -e "$1" ] || [ -L "$1" ]`).
  - Quote variables properly so filenames containing spaces, quotes, newlines, or command-substitution metacharacters stay literal.
- Ensure `trap cleanup EXIT` cleans up all temporary files and directories (`$CHANGED_FILES`, `$SCANNER_DIR`, `$OUT_FILE`) created under `${RUNNER_TEMP:-/tmp}`.

### Supply Chain & Fail-Closed Scanning
- Keep `spidercob-dlp` pinned to an exact version and installed into an isolated temp directory with `--no-save --ignore-scripts` and `SPIDERCOB_TOKEN` unset during `npm install`, so credentials are not leaked to npm and a repo-local `node_modules/.bin/spidercob-dlp` cannot hijack execution.
- Capture scanner JSON output in a regular file (`$OUT_FILE`) rather than a pipe so large payloads from an immediately exiting CLI are not truncated.
- Preserve fail-closed error handling: fail the step on scanner errors (exit code `> 1`) or non-empty `result.errors` in batch JSON output without reporting a clean scan, and exit `1` when findings trigger `fail-on` (scanner exit `1`).

### Lint & Test Commands
- Run the test suite (requires `python3` with `PyYAML`, `bash`, `node`, and `git`):
  ```bash
  bash tests/test_action.sh
  ```
- Validate `action.yml` YAML syntax:
  ```bash
  python3 -c "import yaml; yaml.safe_load(open('action.yml'))"
  ```
- Lint extracted `runs.steps[*].run` scripts and `tests/test_action.sh` with `shellcheck -S warning`; run `actionlint` if workflows are added under `.github/workflows/`.
