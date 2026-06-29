---
name: cicd-pipelines
description: Writes and maintains industry-standard GitHub Actions CI/CD pipelines for TechStream — continuous integration (lint, test, SAST, coverage gates per service), continuous delivery (Docker build + ECR push + ASG rolling deploy with smoke test), IaC validation (Terraform fmt/validate/plan/apply/tfsec/Checkov), and security scanning (Gitleaks, Trivy, CodeQL, OWASP ZAP). Enforces OIDC for AWS auth, branch protection contracts, and idempotent pipeline design. Use when writing, editing, or debugging any GitHub Actions workflow in .github/workflows/.
---

# CI/CD pipelines (GitHub Actions)

The pipeline is the first line of defense: it enforces quality, security, and
correctness before a byte reaches production.

## Pipeline inventory

| File | Purpose | Triggers |
|------|---------|---------|
| `.github/workflows/ci-backend.yml` | Django lint + SAST + test + SCA | push/PR on `apps/backend/` |
| `.github/workflows/ci-frontend.yml` | Angular lint + type-check + test + E2E + SCA | push/PR on `apps/frontend/` |
| `.github/workflows/security.yml` | Gitleaks + Trivy + Checkov/tfsec + CodeQL + ZAP | push to main, PRs, daily cron |
| `.github/workflows/terraform.yml` | fmt/validate + tfsec + Checkov + plan/apply | push/PR on `infra/` |
| `.github/workflows/cd.yml` | Build+push ECR + Trivy gate + ASG refresh + smoke | push to main (after CI) |

## Principles

### OIDC authentication (never long-lived keys)
```yaml
- uses: aws-actions/configure-aws-credentials@v4
  with:
    role-to-assume: ${{ secrets.AWS_DEPLOY_ROLE_ARN }}
    aws-region: us-east-1
```
The GitHub OIDC provider must be registered as an identity provider in the AWS
account, and the IAM role trust policy must scope to the exact repo + branch:
```json
{
  "Condition": {
    "StringEquals": {
      "token.actions.githubusercontent.com:sub": "repo:ORG/REPO:ref:refs/heads/main"
    }
  }
}
```

### Concurrency guards
```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true   # OK for CI
  # cancel-in-progress: false  # REQUIRED for deploy/destroy
```

### Path filters — avoid unnecessary runs
```yaml
on:
  push:
    paths:
      - 'apps/backend/**'
      - '.github/workflows/ci-backend.yml'
```

### Coverage gate (hard fail)
```yaml
- name: Run tests with coverage
  run: pytest --cov=. --cov-fail-under=70 --cov-report=xml
```

### Post-push container scan (second gate)
After pushing to ECR, re-scan the pushed image with Trivy at CRITICAL severity.
This catches any image that slipped through the build-time scan.

## Branch protection contract (configure in GitHub repo settings)

Required status checks before merge to `main`:
- `ci-backend / test` (or `ci-frontend / unit-test` for frontend PRs)
- `security / secrets-scan`
- `terraform / validate` (for infra PRs)

Do NOT require `cd` — deployment is post-merge, not a merge gate.

## Workflow patterns

### Service matrix (build multiple images in parallel)
```yaml
strategy:
  matrix:
    service: [backend, frontend]
steps:
  - name: Build ${{ matrix.service }}
    run: docker build -t techstream-${{ matrix.service }}:${{ github.sha }} apps/${{ matrix.service }}/
```

### Terraform plan comment on PR
Use `actions/github-script` to post the plan output as a PR comment so reviewers
see exactly what infra changes are proposed before approving.

### Smoke test after deploy
```bash
ALB_DNS=$(aws elbv2 describe-load-balancers --names techstream-alb \
  --query 'LoadBalancers[0].DNSName' --output text)
curl -sf --max-time 10 "http://${ALB_DNS}/api/health/" || exit 1
```

## Secrets required in GitHub repository settings

| Secret | Value source |
|--------|-------------|
| `AWS_TERRAFORM_ROLE_ARN` | IAM role for Terraform (plan + apply) |
| `AWS_DEPLOY_ROLE_ARN` | IAM role for ECR push + ASG operations |
| `STAGING_URL` | ALB DNS of staging environment for ZAP |
| `DEPLOY_SNS_TOPIC_ARN` | SNS topic for post-deploy notifications |

## Feedback loop

After editing any workflow:
1. `act` (local GitHub Actions runner) for quick validation, or push to a feature branch.
2. Check the Actions tab for the first run — look for permission errors (OIDC misconfigured)
   and missing secret errors before reporting success.
3. Capture the first clean pipeline run screenshot (`capturing-screenshots`).
4. Document the pipeline gates in the tutorial chapter (`writing-tutorials`).

## Done when
- All five workflows exist, pass on a clean commit, and the PR + push behaviors match
  the trigger rules.
- AWS OIDC is configured (or the user has confirmed the trust policy).
- Required status checks are documented (even if the user enables them manually).
- Branch protection rules are listed.
