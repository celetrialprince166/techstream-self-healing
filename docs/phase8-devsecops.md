# Phase 8 — DevSecOps: Shift-Left Security Scanning

## Goal

Embed security scanning at every layer — secrets detection, static analysis, dependency
auditing, container scanning, IaC scanning, and dynamic analysis — so that vulnerabilities are
caught before they reach production. Each scanner fires in CI and (for the most critical checks)
in pre-commit hooks so developers get feedback within seconds of writing vulnerable code.

## Prerequisites

- All CI/CD pipelines from Phase 7 deployed.
- `pre-commit` installed locally (`pip install pre-commit`).
- Docker available (for Trivy and OWASP ZAP container-based runs).
- GitHub Advanced Security enabled on the repository (free for public repos) for SARIF uploads.

## Concepts

### Why shift-left?

The cost of fixing a vulnerability grows exponentially with how late it is caught:

| Stage caught | Relative cost |
|---|---|
| Pre-commit (developer's machine) | 1× |
| CI on pull request | 10× |
| Post-merge / pre-production | 100× |
| Production | 1000× |

Shift-left puts the cheapest tools at the earliest stage. The pre-commit hook catches a hardcoded
secret before it is even committed to history (where it would need a force-push or `git filter-repo`
to remove). The CI security pipeline catches container CVEs and IaC misconfigurations before the
code reaches the merge queue.

### Defence in depth — one scanner per attack surface

No single scanner covers every vulnerability class. The stack is layered:

| Scanner | Attack surface | Stage |
|---|---|---|
| **Gitleaks** | Hardcoded secrets / credentials | Pre-commit + CI |
| **Bandit** | Python SAST (injection, weak crypto, shell commands) | Pre-commit + CI |
| **ESLint security plugin** | TypeScript/JavaScript SAST (XSS, injection, eval) | Pre-commit + CI |
| **Safety** | Python dependency CVEs (SCA) | CI |
| **npm audit** | Node.js dependency CVEs (SCA) | CI |
| **Trivy** | Container image CVEs + filesystem scan | CI |
| **tfsec** | Terraform IaC misconfigurations | CI |
| **Checkov** | Terraform + Dockerfile policy violations | CI |
| **CodeQL** | Deep Python + TypeScript semantic analysis | CI |
| **OWASP ZAP** | Dynamic application security testing (DAST) | CI (on PRs) |

Each scanner sees a different slice: Bandit sees code paths, Trivy sees what packages were
actually installed in the image, and ZAP sees what the running application responds to. Overlap
between scanners is intentional — a finding that two scanners independently surface is more likely
to be a real issue than a false positive from one.

### SARIF — the universal findings format

Most of these scanners can emit SARIF (Static Analysis Results Interchange Format). GitHub
Actions uploads SARIF to GitHub Advanced Security:

```yaml
- name: Upload SARIF
  uses: github/codeql-action/upload-sarif@v3
  with:
    sarif_file: results.sarif
```

This populates the **Security → Code scanning** tab with annotated findings linked to the exact
file and line. Developers see the finding in their PR without leaving GitHub.

## Steps

### 1. Pre-commit hooks (`.pre-commit-config.yaml`)

The pre-commit hook chain runs on every `git commit`:

```yaml
repos:
  - repo: https://github.com/gitleaks/gitleaks
    rev: v8.18.2
    hooks:
      - id: gitleaks

  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.4.4
    hooks:
      - id: ruff
        args: [--fix]
      - id: ruff-format

  - repo: https://github.com/PyCQA/bandit
    rev: 1.7.8
    hooks:
      - id: bandit
        args: [-r, apps/backend, -ll]

  - repo: https://github.com/pre-commit/mirrors-prettier
    rev: v3.1.0
    hooks:
      - id: prettier
        types_or: [javascript, typescript, json, yaml, markdown]

  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v4.6.0
    hooks:
      - id: no-commit-to-branch
        args: [--branch, main]
      - id: trailing-whitespace
      - id: check-yaml
      - id: check-json
```

Install with `pre-commit install` once. The `no-commit-to-branch` hook prevents direct commits to
`main` — the branch is protected at both the repository and local hook layers.

### 2. Secrets detection — Gitleaks

Gitleaks scans the entire git history for patterns matching known secret formats (API keys, JWT
tokens, AWS credentials, private keys, connection strings). It runs in two places:

- **Pre-commit**: catches new secrets before they enter history. Fast (~1s for a single commit).
- **CI** (`security.yml`): full history scan on every push, covering secrets that were added before
  Gitleaks was installed. The CI scan is slower (~30s for a medium repo) but comprehensive.

A `.gitleaks.toml` allowlist can suppress false positives (e.g., test fixtures that look like
tokens but are not). Every suppression must include a comment explaining why it is safe.

### 3. Python SAST — Bandit

Bandit performs abstract syntax tree analysis of Python code. It catches:
- `subprocess.call` / `os.system` with unsanitised input (command injection)
- `eval()` and `exec()` calls
- Weak cryptography (`MD5`, `SHA1` without `usedforsecurity=False`)
- Hardcoded password assignments (`password = "..."`)
- `assert` statements in non-test code (bypassed with `-O` flag at runtime)

Bandit runs at severity level `-ll` (medium and above) to reduce noise. CRITICAL findings fail the
pipeline; MEDIUM findings generate warnings but do not block (configurable via `--exit-zero`).

### 4. TypeScript SAST — ESLint security plugin

`eslint-plugin-security` adds rules that catch JavaScript-specific vulnerabilities:
- `security/detect-object-injection` — property access via user-controlled string (prototype pollution)
- `security/detect-non-literal-regexp` — RegExp with user input (ReDoS)
- `security/detect-eval-with-expression` — `eval()` with dynamic content

The Angular frontend's `.eslintrc.json` extends `plugin:security/recommended`. All findings at
ERROR level block the lint job in CI.

### 5. Dependency auditing — Safety + npm audit

**Safety** scans `requirements.txt` against the PyPI Advisory Database for known CVEs. Run in CI
with:
```bash
pip install safety
safety check -r apps/backend/requirements.txt --output json > safety-report.json
```

**npm audit** scans `package.json` and `package-lock.json` against the npm advisory database.
```bash
cd apps/frontend && npm audit --audit-level=high
```

Both fail the pipeline on HIGH or CRITICAL severity findings. MODERATE findings generate a warning
but do not block (to avoid blocking on transitive dependencies where no fix is available).

### 6. Container scanning — Trivy

Trivy scans the built Docker images for OS package CVEs (Alpine/Debian packages installed in the
image layer) and language-specific CVEs (Python packages from `pip`, Node modules from `npm`).

```yaml
- name: Scan backend image
  uses: aquasecurity/trivy-action@master
  with:
    image-ref: ${{ env.BACKEND_IMAGE }}
    format: sarif
    output: trivy-results.sarif
    severity: CRITICAL,HIGH
    ignore-unfixed: true
```

`ignore-unfixed: true` suppresses findings where no patched version exists — these represent
acceptable risk (the vendor hasn't released a fix yet) rather than a fixable vulnerability.
Without this flag, Trivy becomes noisy on base image CVEs that are out of the project's control.

### 7. IaC scanning — tfsec + Checkov

Both tfsec and Checkov scan the Terraform source in `infra/terraform/`:

- **tfsec** focuses on provider-specific misconfigurations: S3 buckets without versioning or
  encryption, security groups with open `0.0.0.0/0` ingress on sensitive ports, IAM policies
  with `Action: "*"`, RDS instances without deletion protection.
- **Checkov** adds a policy library covering Terraform, Dockerfiles, and Kubernetes manifests.
  It can cross-reference related resources (e.g., checks that an S3 bucket policy matches the
  bucket's encryption setting).

Both run with `soft_fail: false` — a CRITICAL finding blocks the PR. Accepted risks are suppressed
inline:
```hcl
# checkov:skip=CKV_AWS_79: IMDSv2 is enforced via aws_launch_template, not instance resource
resource "aws_instance" "monitoring" { ... }
```

### 8. Deep semantic analysis — CodeQL

CodeQL builds a code-property graph of the entire Python and TypeScript codebase and runs
dataflow queries to find:
- SQL injection (user input flowing into a raw query)
- Path traversal (user input flowing into a file path)
- XSS (user input flowing into a template without escaping)
- Insecure deserialization

CodeQL runs as part of the security workflow on PRs. It is slower than Bandit or ESLint (~5 min
for this repo) but catches multi-step vulnerabilities that pattern-matching scanners miss.

### 9. Dynamic testing — OWASP ZAP

ZAP starts the backend API server, sends a crawl of known endpoints, and attempts active scanning
for injection, authentication bypass, and disclosure vulnerabilities against the running application:

```yaml
- name: OWASP ZAP baseline scan
  uses: zaproxy/action-baseline@v0.14.0
  with:
    target: http://localhost:8000
    rules_file_name: .zap/rules.tsv
    fail_action: true
```

ZAP runs on PRs only (not on push to main) because it requires the application to be running and
takes ~3 minutes. A `.zap/rules.tsv` file can suppress known false positives (e.g., the Django
debug toolbar endpoint in test mode).

## Verification

```bash
# Run the full pre-commit suite locally
pre-commit run --all-files

# Confirm no secrets in current HEAD
gitleaks detect --source . --verbose

# Run Bandit manually
bandit -r apps/backend -ll -f txt

# Check Python dependencies
safety check -r apps/backend/requirements.txt

# Scan frontend dependencies
cd apps/frontend && npm audit --audit-level=high

# Run tfsec locally
tfsec infra/terraform/ --minimum-severity HIGH

# Run Checkov locally
checkov -d infra/terraform/ --framework terraform
```

After a push, the GitHub Security tab should show findings from CodeQL, Trivy, tfsec, and Checkov
with file/line annotations.

## Troubleshooting

**Gitleaks false positive on a test fixture**: Add a `.gitleaks.toml` with:
```toml
[[allowlist.regexes]]
description = "Test fixture token"
regex = "TEST_TOKEN_[A-Z0-9]{32}"
```

**Trivy HIGH on base image CVE with no fix**: Use `ignore-unfixed: true` in the Trivy action.
Optionally pin a newer base image version that has the fix backported.

**Checkov CKV_AWS_xx blocking on an intentional design choice**: Suppress inline with
`# checkov:skip=<id>: <reason>`. Document the reason — suppressions without explanation are
a code smell.

**ZAP alerts on Django's CSRF token endpoint**: Add a `PASS` rule in `.zap/rules.tsv` for the
`Anti-CSRF Tokens Check` on the Django login endpoint — this is expected behaviour.

## Cost and teardown

All scanners run as GitHub Actions steps — no additional infrastructure cost. CodeQL and
OWASP ZAP add ~5–8 minutes to the CI runtime on PRs. No billed AWS resources are created.

## Key takeaways

- Pre-commit hooks provide sub-second feedback on secrets and lint violations before code is even
  committed, eliminating the most embarrassing class of mistakes (committed credentials).
- No single scanner covers the full attack surface. The layered approach (SAST + SCA + container +
  IaC + DAST) catches different vulnerability classes that are invisible to the others.
- `soft_fail: false` on IaC scanners makes the security gate real. Advisory-only mode is not a
  security gate — it is a warning system that developers learn to ignore.
- SARIF integration brings findings directly into the GitHub PR review UI, reducing the friction of
  acting on security findings to near zero.
- The distinction between pre-commit (fast, developer-facing) and CI (thorough, authoritative) is
  deliberate: pre-commit optimises for developer experience; CI optimises for correctness and
  auditability.
