---
name: devsecops-scanning
description: Implements the TechStream DevSecOps security scanning layer — SAST (Bandit for Python, ESLint security plugin for TypeScript, CodeQL), secrets detection (Gitleaks in CI and as a pre-commit hook), container scanning (Trivy for images and filesystem), IaC scanning (tfsec + Checkov for Terraform), SCA (Safety for Python, npm audit for Node), and DAST (OWASP ZAP baseline against staging). All findings surface in GitHub Security tab as SARIF. Use when adding, configuring, or debugging any security scanning step, or when triaging scan findings.
---

# DevSecOps scanning

Security is embedded from the first commit. Every layer of the stack has a corresponding
scan; findings are tracked as SARIF in GitHub Security so nothing is lost or ignored
without justification.

## Scanning matrix

| Layer | Tool | Format | Severity gate |
|-------|------|--------|--------------|
| Secrets in code/history | Gitleaks | GitHub native | ANY leak = hard fail |
| Python SAST | Bandit | SARIF → Security tab | MEDIUM+ = fail |
| TypeScript SAST | ESLint security plugin | SARIF | error = fail |
| Deep SAST + data flow | CodeQL | SARIF | security-and-quality |
| Python SCA (CVEs) | Safety | JSON + exit-code | HIGH CVE = fail |
| Node SCA (CVEs) | npm audit | exit-code | HIGH CVE = fail |
| Container image | Trivy | SARIF + table | CRITICAL = fail |
| IaC Terraform | tfsec | SARIF | CRITICAL = fail |
| IaC Terraform | Checkov | SARIF | CRITICAL/HIGH = fail |
| DAST (staging) | OWASP ZAP baseline | HTML report | advisory initially |

## Tool configurations

### Bandit (`pyproject.toml`)
```toml
[tool.bandit]
exclude_dirs = ["*/migrations", "*/tests"]
severity = "medium"
confidence = "medium"
```

### Trivy (container)
```yaml
- uses: aquasecurity/trivy-action@master
  with:
    image-ref: techstream-backend:${{ github.sha }}
    format: sarif
    output: trivy.sarif
    severity: CRITICAL,HIGH
    exit-code: '1'
    ignore-unfixed: false
```

### Checkov (IaC)
```yaml
- uses: bridgecrewio/checkov-action@master
  with:
    directory: infra/terraform
    framework: terraform
    soft_fail: false
    skip_check: CKV_AWS_86,CKV_AWS_91   # ALB access-logs require dedicated S3 — defer
```

Maintain a `checkov.yaml` beside `infra/terraform/` that documents every skipped check:
```yaml
# checkov.yaml
skip-check:
  - CKV_AWS_86   # ALB access-logs: requires separate S3 bucket — tracked in issue #42
  - CKV_AWS_91   # Same — ALB access-log bucket
```

### .trivyignore
```
# CVE-XXXX-XXXX: no fix available upstream; base image pinned at 3.12.x -- review 2026-12-31
```

### OWASP ZAP baseline
ZAP runs `baseline-scan` (passive scan only) against the staging ALB URL. The initial
run is advisory (`fail_action: false`) until the team has triaged the baseline findings
and confirmed false-positives vs. real issues. Promote to blocking once clean.

## Pre-commit hook setup (`.pre-commit-config.yaml`)

```yaml
repos:
  - repo: https://github.com/gitleaks/gitleaks
    rev: v8.18.4
    hooks:
      - id: gitleaks
  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.4.0
    hooks:
      - id: ruff
        args: [--fix]
      - id: ruff-format
  - repo: https://github.com/PyCQA/bandit
    rev: 1.7.8
    hooks:
      - id: bandit
        args: ["-r", "apps/backend/backend", "--severity-level", "medium"]
        exclude: "tests/"
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v4.6.0
    hooks:
      - id: trailing-whitespace
      - id: end-of-file-fixer
      - id: check-yaml
      - id: check-json
      - id: check-merge-conflict
      - id: detect-private-key
```

## SARIF upload pattern (all scanners)

```yaml
- uses: github/codeql-action/upload-sarif@v3
  if: always()
  with:
    sarif_file: tool-results.sarif
    category: tool-name   # groups findings in Security tab
```

## Triage workflow

1. **New finding lands in Security tab** → assign severity, assess exploitability.
2. **True positive** → create GitHub issue (label `security`), fix within SLA:
   - CRITICAL: 48h
   - HIGH: 7 days
   - MEDIUM: 30 days
3. **False positive** → dismiss in Security tab with justification; add to
   `.trivyignore` / `checkov.yaml` / Bandit `# nosec` with comment + expiry date.
4. **Accepted risk** → document in `docs/security/accepted-risks.md`.

## Done when
- All scanners run in CI and upload SARIF to GitHub Security tab.
- Pre-commit hooks are committed to `.pre-commit-config.yaml`.
- Zero CRITICAL findings outstanding (or all are documented accepted-risks).
- A triage record exists for any HIGH finding older than 7 days.
