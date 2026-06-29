# Phase 7 — CI/CD Pipelines

## Goal

Automate every quality gate so that no code can reach production without passing lint, unit tests,
security scans, and a container build. Five GitHub Actions workflows enforce the full SDLC loop:
CI on every push, IaC validation on every Terraform change, security scanning on every PR, CD on
every merge to main, and a real gate that blocks deploy until CI has passed.

## Prerequisites

- GitHub repository with `main` as the default branch.
- AWS IAM OIDC provider configured for GitHub Actions (no long-lived credentials stored as secrets).
- AWS ECR repositories for backend and frontend images.
- The following repository secrets and variables set in GitHub:
  - `AWS_ROLE_ARN` — IAM role to assume via OIDC
  - `AWS_ACCOUNT_ID` — for ECR image tags
  - `ECR_BACKEND_REPO` / `ECR_FRONTEND_REPO` — repository URIs
  - `ASG_NAME` — the Auto Scaling Group to update on deploy

## Concepts

### Why OIDC instead of long-lived IAM credentials?

Traditional CI setups store an `AWS_ACCESS_KEY_ID` + `AWS_SECRET_ACCESS_KEY` as GitHub repository
secrets. These are permanent credentials: if they leak (log output, a dependency, a misconfigured
secret masking rule), they remain valid until manually rotated.

OIDC (OpenID Connect) eliminates the stored secret entirely. GitHub's OIDC provider issues a
short-lived JWT for each workflow run. The IAM role's trust policy verifies the JWT's claims
(`sub`, `aud`, `repository`) and issues temporary credentials valid only for that run. Compromise
of a run's credentials expires automatically — no manual rotation needed.

The tradeoff: the IAM trust policy and the OIDC provider must be pre-configured. This is a one-time
setup (Terraform module `iam/github-oidc`), after which every workflow gains the same security
posture with zero additional effort.

### Why concurrency groups?

```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true
```

Without this, a rapid sequence of pushes queues multiple workflow runs. The queue drains slowly,
wasting minutes and credits on stale code. `cancel-in-progress: true` kills the older run the
moment a newer one starts for the same branch. The tradeoff: a cancelled run produces no artifact
— if a run was uploading coverage data when cancelled, that upload is lost. For CI this is
acceptable; for CD (which deploys to production) the concurrency group is intentionally omitted so
a deploy is never silently cancelled mid-flight.

### The deploy gate pattern

The CD workflow's `guard` job polls the GitHub Checks API to verify that `ci-backend` and
`ci-frontend` have passed on the exact commit SHA being deployed:

```yaml
guard:
  name: Verify CI checks passed
  runs-on: ubuntu-latest
  permissions:
    checks: read
  steps:
    - name: Wait for CI checks to pass on this commit
      env:
        GH_TOKEN: ${{ github.token }}
      run: |
        for i in $(seq 1 30); do
          RESULT=$(gh api repos/${{ github.repository }}/commits/${{ github.sha }}/check-runs \
            --jq '[.check_runs[] | select(.name | test("ci-backend|ci-frontend"))] |
                  if length == 0 then "pending"
                  elif all(.conclusion == "success") then "success"
                  elif any(.conclusion == "failure") then "failure"
                  else "pending" end')
          [ "$RESULT" = "success" ] && exit 0
          [ "$RESULT" = "failure" ] && exit 1
          sleep 10
        done
        exit 1
```

This is stronger than a simple `needs:` dependency between jobs. `needs:` only enforces ordering
within the same workflow run. If a developer pushes directly to `main` (bypassing a PR), the `cd`
workflow fires but the `ci-backend` and `ci-frontend` workflows are separate runs. The Checks API
query reaches across workflow boundaries to verify the commit's actual CI state before any ECR push
or ASG update begins.

## Steps

### 1. Backend CI (`ci-backend.yml`)

Triggers on push/PR to any branch touching `apps/backend/` or the workflow file itself.

Jobs in order:

**lint** — Ruff (fast linting + import sorting), Bandit (SAST for common Python security
anti-patterns). Both run from `apps/backend/` with pinned tool versions via `pip install`.

**test** — Django `pytest` with `--cov=. --cov-fail-under=70 --cov-report=xml`. The 70%
threshold is a hard gate: the job exits non-zero if coverage drops below it. Coverage XML is
uploaded as an artifact and to Codecov (if configured). The Django settings module is set via
`DJANGO_SETTINGS_MODULE=table_tennis_app.settings`.

**build** — `docker build` from `apps/backend/Dockerfile`. The image is tagged with the commit
SHA and pushed to ECR only on merge to `main`. On PRs, the build runs but does not push (validates
the Dockerfile without producing an artifact that won't be used).

### 2. Frontend CI (`ci-frontend.yml`)

Triggers on push/PR touching `apps/frontend/`.

Jobs:

**lint** — ESLint with `@typescript-eslint/recommended` and `plugin:@angular-eslint/recommended`.
Prettier check (`--check`) catches formatting drift without modifying files.

**unit-test** — `ng test --watch=false --browsers=ChromeHeadless --code-coverage
--coverage-reporter=lcov`. A post-step parses the `lcov.info` output and enforces 60% line
coverage, failing the job if below threshold. Coverage HTML is uploaded as an artifact.

**e2e** — Cypress against a locally-started Angular dev server. Runs on PRs and on push to `main`
(not on feature-branch pushes, to save credits). The `wait-on` pattern ensures the dev server is
accepting connections before the test suite fires.

### 3. Terraform CI (`terraform.yml`)

Triggers on push/PR touching `infra/terraform/`.

Jobs:

**validate** — `terraform fmt -check -recursive`, `terraform init`, `terraform validate`. Format
check fails immediately on any unformatted file; `validate` catches provider schema violations
before a plan is attempted.

**security** — tfsec and Checkov with `soft_fail: false`. Both scanners exit non-zero on any
finding at or above HIGH severity, blocking merge. SARIF reports are uploaded to GitHub Advanced
Security so findings appear in the Security tab.

**plan** — `terraform plan -out=tfplan` on PRs. The plan output is posted as a PR comment so
reviewers can see exactly what will change before approving. The plan artifact is saved for the
apply job.

**apply** — `needs: [validate, security]`. Runs only on push to `main`. Uses the saved plan
artifact when available to ensure `apply` executes the same plan that was reviewed.

### 4. Security scanning (`security.yml`)

Triggers on push/PR touching `apps/` or `infra/`.

Runs in parallel: Gitleaks (secret detection, full history scan), Safety (Python SCA), npm audit
(Node SCA), Trivy (container filesystem scan), tfsec + Checkov (IaC), CodeQL (deep Python/TS
static analysis). All scanners emit SARIF for GitHub Advanced Security integration.

### 5. Continuous Delivery (`cd.yml`)

Triggers on push to `main` or manual `workflow_dispatch`.

Jobs in order: `guard` (Checks API gate) → `build-backend` and `build-frontend` (parallel ECR
push) → `deploy` (ASG rolling update via `aws autoscaling start-instance-refresh`).

The instance refresh uses `MinHealthyPercentage: 80` so at least 80% of instances remain healthy
during the rollout. The deploy job waits for the refresh to complete before the workflow exits,
so a failed rollout is immediately visible in the workflow run rather than failing silently in the
background.

## Verification

```bash
# Confirm all five workflow files exist
ls .github/workflows/

# Check that the guard job is wired correctly
grep -A5 "needs: guard" .github/workflows/cd.yml

# Confirm soft_fail is false for IaC scanners
grep soft_fail .github/workflows/security.yml .github/workflows/terraform.yml
```

On any push to `main`, the GitHub Actions tab should show five workflow runs: CI backend, CI
frontend, Terraform CI, Security, and CD — in that order, with CD blocked until the CI runs
complete on that commit SHA.

## Troubleshooting

**OIDC auth fails with "Could not assume role"**: Check that the IAM trust policy's `Condition`
block matches the exact repository name and branch. The `sub` claim format is
`repo:<owner>/<repo>:ref:refs/heads/<branch>`. A typo in the repo name silently breaks auth.

**Checkov fails on every PR**: `soft_fail: false` means any finding blocks. Run
`checkov -d infra/terraform` locally first. Known accepted risks should be suppressed with an
inline `# checkov:skip=<check-id>: <reason>` comment in the `.tf` file, not by restoring
`soft_fail: true`.

**CD guard times out**: The 30-iteration / 10-second poll covers 5 minutes. If CI takes longer
(large test suite, slow ECR push), increase the iteration count. The timeout exits 1, blocking the
deploy — this is intentional to prevent deploying a commit whose CI state is unknown.

## Cost and teardown

GitHub Actions minutes are free for public repositories. For private repositories, the five
workflows consume approximately 8–12 minutes per push to `main` (parallelism reduces wall-clock
time significantly). No additional AWS cost beyond ECR storage (fractions of a cent per GB).

## Key takeaways

- OIDC eliminates long-lived credentials from secrets storage entirely — the trust relationship
  lives in IAM, not in a GitHub secret that could be logged or stolen.
- The Checks API guard is the critical difference between "CI is required on PRs" and "CI must
  pass before any deploy, regardless of how the commit reached main".
- `soft_fail: false` on IaC scanners transforms them from noise generators into real gates — every
  CRITICAL finding either gets fixed or gets an explicit accepted-risk annotation.
- Concurrency cancellation keeps CI snappy for fast iteration; omitting it from CD prevents silent
  mid-flight cancellation of a production deploy.
- The plan-then-apply pattern ensures reviewers see exactly what will change in AWS before
  approving a merge, not just what the Terraform source says.
