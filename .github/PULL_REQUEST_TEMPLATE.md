## Summary

<!-- What does this PR do? One paragraph. -->

## Type of change

- [ ] Bug fix
- [ ] New feature / new phase
- [ ] Terraform infrastructure change
- [ ] CI/CD pipeline change
- [ ] Documentation / tutorial chapter
- [ ] Refactor (no functional change)

## Checklist

### Code quality
- [ ] `ruff check` and `ruff format` pass (Python)
- [ ] `eslint` and `prettier --check` pass (TypeScript)
- [ ] No new `TODO/FIXME` without a linked issue

### Tests
- [ ] Tests added/updated for all new behavior
- [ ] Backend coverage ≥ 70% (`pytest --cov-fail-under=70`)
- [ ] Frontend unit tests pass (`ng test --watch=false`)
- [ ] E2E Cypress golden paths pass (if frontend changed)

### Security
- [ ] No secrets or credentials committed (`gitleaks` pre-commit hook passed)
- [ ] Bandit scan clean (no MEDIUM+ findings)
- [ ] Trivy container scan clean (no CRITICAL) — if Dockerfile changed
- [ ] Checkov + tfsec clean — if Terraform changed
- [ ] IAM roles/policies follow least-privilege (no `Action:"*"` or `Resource:"*"`)

### Infrastructure (if applicable)
- [ ] `terraform fmt -check` passes
- [ ] `terraform validate` passes
- [ ] Terraform plan reviewed and attached (or linked to CI run)
- [ ] Teardown path documented

### Documentation
- [ ] Tutorial chapter updated (`docs/`) — if phase-level change
- [ ] Screenshots captured to `docs/assets/` — if visual evidence needed
- [ ] `AGENTS.md` roadmap status updated — if phase completed

## Testing evidence

<!-- Paste key test output, coverage report, or link to the CI run -->

## Screenshots / dashboards

<!-- For observability, self-healing, or UI changes: attach before/after screenshots -->

## Teardown reminder

<!-- If this PR provisions billed AWS resources, note the teardown command here -->
