# SpiderCob DLP Secret Scan — ML-Powered GitHub Action

> **Best results** — uses SpiderCob ML models for high-accuracy detection with minimal false positives. Free account required.
> Looking for offline/no-signup scanning? Try [spidercob/scan-action](https://github.com/marketplace/actions/spidercob-security-scan).

Scan your code for hardcoded secrets, PII, and vulnerabilities on every push and pull request — powered by the SpiderCob ML engine.

- **ML-powered** — intent classification reduces false positives (real secrets vs test mocks)
- Detects 40+ secret patterns: AWS, GitHub, OpenAI, Anthropic, Stripe, Slack, Google, and more
- Detects PII: SSN, credit cards, email addresses, phone numbers
- Detects vulnerable code: SQL injection, command injection, XSS, path traversal, and more
- Smart diff detection — only scans files changed in the PR
- Inline GitHub annotations on the PR diff
- Free — sign up at [spidercob.com](https://spidercob.com/register)

## Quick start

```yaml
name: Security Scan
on: [push, pull_request]

jobs:
  spidercob:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - uses: SpiderCob/dlp-scan-action@v1
        with:
          token: ${{ secrets.SPIDERCOB_TOKEN }}
```

Add `SPIDERCOB_TOKEN` to your repository secrets — get one free at [spidercob.com/register](https://spidercob.com/register).

**Data handling:** The cloud action uploads the full contents of each selected file to the SpiderCob API for scanning. GitHub logs and annotations report finding metadata (severity, type, and file/line when available) and masked previews only, not raw matched secrets, PII, or surrounding context.

## Inputs

| Input | Default | Description |
|---|---|---|
| `token` | required | SpiderCob API token (`secrets.SPIDERCOB_TOKEN`) |
| `paths` | auto | Files, directories, or globs to scan. Use one path per line for filenames containing spaces. Directories are scanned recursively, skipping `.git` and `node_modules`. When omitted, scans changed files except deletions. |
| `fail-on` | `HIGH` | Minimum severity to fail: `CRITICAL`, `HIGH`, `MEDIUM`, `LOW` |
| `track` | `guardian` | `guardian` (secrets + PII) or `sentinel` (malware) |
| `secrets-only` | `false` | Only scan for secrets and credentials (faster) |

## Outputs

| Output | Description |
|---|---|
| `findings-count` | Total findings across all scanned files |
| `highest-severity` | Highest severity found: `CRITICAL`, `HIGH`, `MEDIUM`, `LOW`, `NONE` |

The scan step exits `0` when no findings meet the configured threshold, `1` when findings meet or exceed it, and `2` when scanning fails or any requested file could not be scanned. Scan errors do not emit findings outputs.

## Examples

**Fail only on CRITICAL:**
```yaml
- uses: SpiderCob/dlp-scan-action@v1
  with:
    token: ${{ secrets.SPIDERCOB_TOKEN }}
    fail-on: CRITICAL
```

**Malware scan:**
```yaml
- uses: SpiderCob/dlp-scan-action@v1
  with:
    token: ${{ secrets.SPIDERCOB_TOKEN }}
    track: sentinel
```

**Use outputs:**
```yaml
- uses: SpiderCob/dlp-scan-action@v1
  id: scan
  with:
    token: ${{ secrets.SPIDERCOB_TOKEN }}
- run: echo "Found ${{ steps.scan.outputs.findings-count }} issues"
```

## Which action should I use?

| | Cloud: `SpiderCob/dlp-scan-action@v1` | Offline alternative: [`SpiderCob/scan-action`](https://github.com/SpiderCob/scan-action) |
|---|---|---|
| **Detection** | ML-powered, high accuracy | Regex only |
| **False positives** | Minimal (ML filters test data) | Higher |
| **Account needed** | Yes (free) | No |
| **Internet required** | Yes | No |
| **Recommendation** | Most users | Air-gapped / privacy-first |

The historical `SpiderCob/dlp-scan-action@v1.0.1` tag is a different, incompatible offline action: it ran `dlp-patterns`, accepted `path` (singular), and did not use a token. Do not use that legacy tag as a CI gate; it can report a successful scan despite findings. To migrate to the cloud action, use `@v1`, replace `path` with `paths`, and supply `token`. If files must stay local, migrate to `SpiderCob/scan-action` or use [`dlp-patterns`](https://github.com/SpiderCob/dlp-patterns) directly instead.

## Learn more

- [SpiderCob on PyPI](https://pypi.org/project/spidercob/)
- [SpiderCob Enterprise](https://spidercob.com) — full DLP platform with dashboard, ICAP proxy, audit trail
