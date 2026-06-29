# AGENTS.md — TechStream "Self-Healing System"

> Operating contract for any AI agent working in this repo. Read this first, then
> let the **skills** do the heavy lifting. The routing table (§4) tells you which
> skill fires for the work in front of you — you should rarely need to be told.
>
> This repo was scaffolded from the **fincorp-immutable-dr** lab, reusing its
> orchestration framework (agents, skills, screenshot + tutorial discipline,
> Terraform patterns) and the same application codebase. The full task brief is in
> **NEXT-LAB.md** — read it second.

---

## 1. What this project is

**TechStream** wants to reduce their **Mean Time To Resolution (MTTR)**. They need a
system that not only monitors their application but **automatically detects anomalies
and attempts to fix them before waking an engineer**. This repo delivers that as a
documented, reproducible lab with three objectives:

1. **Golden-Signal monitoring** — deploy the application and a monitoring stack that
   dashboards the four Golden Signals: **Latency, Traffic, Errors, Saturation**.
2. **Self-healing** — a chaos script injects an incident (CPU spike or HTTP 500s);
   an alert on **Error Rate > 5%** routes through **EventBridge** to a **Lambda or
   SSM Run Command** that automatically **restarts the service or scales the ASG out**
   — recovering with no human in the loop.
3. **AI root-cause analysis** — **Amazon DevOps Guru** (or similar) is enabled on the
   stack; the chaos is re-run and the DevOps Guru insight (anomaly correlation) is
   exported as evidence.

The application under test is the reused **pongapp** source under `apps/` (Angular front
end + Django backend) — it plays the role of the monitored "buggy web server." The point
of the lab is the **monitoring, self-healing, and AI-RCA machinery**, not the app.

### Locked architecture decisions (do not re-litigate)
| Choice | Decision |
|--------|----------|
| Monitoring stack | **Prometheus + Grafana** (self-hosted), with Alertmanager for the alert rule |
| Compute for the app | **EC2 + Auto Scaling Group** behind an ALB (so "restart service" *and* "scale the ASG out" are both first-class) |
| Remediation target | Scaffold **both** a Lambda module and an SSM Run Command path; the build phase picks the wiring (recommended: alert → EventBridge → Lambda → SSM/ASG) |
| Region | `us-east-1` primary, single region (DevOps Guru + EventBridge available there). Configurable via `var.region`. |

| Component | Role |
|-----------|------|
| EC2 + Auto Scaling Group | runs the application (the monitored "web server") |
| Application Load Balancer | edge; source of Latency / Traffic / Error metrics |
| Prometheus + Grafana + Alertmanager | Golden-Signal scrape, dashboards, and the Error-Rate>5% alert |
| Chaos script | injects CPU saturation / HTTP 500s to simulate an incident |
| EventBridge → Lambda / SSM | the self-healing path: restart the service or scale the ASG out |
| Amazon DevOps Guru | AI/ML anomaly correlation and insight export |

---

## 2. Prime directives

1. **Self-healing is proven, not asserted.** The remediation must actually fire from a
   real injected incident and recover the service with no human action; **measure the
   MTTR** (incident start → automatic recovery) the way the prior lab measured RTO.
2. **Golden Signals first.** Every dashboard and alert traces back to Latency, Traffic,
   Errors, or Saturation. The Error-Rate>5% alert is the trigger of record.
3. **Least-privilege IAM everywhere.** The remediation Lambda / SSM role can do only what
   it needs (restart the service, set ASG desired capacity) on only the target resources.
   No `Action:"*"`. No plaintext secrets — use SSM Parameter Store / Secrets Manager.
4. **Idempotent, safe remediation.** The auto-fix must be safe to fire repeatedly and must
   not mask a real outage silently — it should log/notify what it did (RCA-friendly).
5. **Document as you build, not after.** Every meaningful step produces evidence (a
   screenshot or captured output via `capturing-screenshots`) and a tutorial chapter
   (`writing-tutorials`). The submission is documentation + a live walkthrough.
6. **Cost-aware and reversible.** EC2/ASG, the Prometheus/Grafana instance, the ALB, and
   **DevOps Guru bill continuously** (DevOps Guru bills per resource analyzed — disable it
   in teardown). Always provide a teardown path and remind the user to run it.
7. **Skills are automatic.** Match your task to the routing table (§4) and invoke the
   skill yourself.
8. **Explain the "why".** State the trade-off behind each architectural choice — this lab
   is also for learning, and the docs are graded.

---

## 3. Roadmap (the lab arc)

Each phase ends with docs + screenshots committed, and (where it's a claim) a proof.

| # | Phase | Primary skill(s) | Status |
|---|-------|------------------|--------|
| 0 | Framework: AGENTS.md + skills + agents (scaffolded from fincorp lab) | — | ✅ done |
| 1 | Foundation: network (public+private), the app on EC2/ASG behind an ALB, remote state | `provisioning-aws-infra` | ✅ done |
| 2 | Golden-Signal monitoring: Prometheus + Grafana + Alertmanager; dashboard Latency/Traffic/Errors/Saturation | `golden-signal-monitoring` | ✅ done |
| 3 | Chaos injection: a script that spikes CPU / generates HTTP 500s | `chaos-engineering` | ✅ done |
| 4 | Self-healing: alert (Error Rate > 5%) → EventBridge → Lambda/SSM → restart service or scale ASG; prove auto-recovery + measure MTTR | `self-healing-remediation` | ✅ done |
| 5 | AI RCA: enable DevOps Guru, re-run chaos, export the insight correlation | `ai-rca-devops-guru` | ✅ done |
| 6 | Documentation + live-walkthrough script + README + per-phase interactive deep-dive artifacts | `writing-tutorials` / `writing-readmes` | ✅ done |
| 7 | CI/CD pipelines: GitHub Actions for backend CI, frontend CI, CD (ECR → ASG), IaC validation; OIDC AWS auth; branch protection | `cicd-pipelines` | ✅ done |
| 8 | DevSecOps: Gitleaks, Bandit, Trivy (containers), Checkov + tfsec (IaC), CodeQL, Safety/npm audit (SCA), OWASP ZAP (DAST); pre-commit hooks | `devsecops-scanning` | ✅ done |
| 9 | Quality gates: Ruff + flake8, ESLint + Prettier, mypy, pytest coverage ≥70%, complexity limits, pre-commit enforcement | `quality-gates` / `testing-strategy` | ✅ done |

---

## 4. Skill routing — invoke these AUTOMATICALLY

When your work matches the **trigger**, load and follow that skill without being asked.
If two apply, the more specific wins; chain them (any build step also triggers
`capturing-screenshots` + `writing-tutorials`).

| If you are… | Use skill |
|-------------|-----------|
| Writing/editing any Terraform (`.tf`): VPC/subnets, EC2/ASG, ALB, IAM, Lambda, EventBridge, SSM, remote state | `provisioning-aws-infra` |
| Standing up Prometheus/Grafana/Alertmanager, building dashboards, or defining the Golden-Signal alert rules | `golden-signal-monitoring` |
| Writing or running the chaos script (CPU spike, HTTP 500s), or simulating the incident | `chaos-engineering` |
| Wiring an alert → EventBridge → Lambda/SSM auto-remediation, or proving/measuring the recovery (MTTR) | `self-healing-remediation` |
| Enabling DevOps Guru, triggering it, or exporting/interpreting an insight | `ai-rca-devops-guru` |
| Building/fixing the app Dockerfile or verifying the image | `containerizing-services` |
| Any step where visual proof helps — dashboards, alarm state, the recovery, the DevOps Guru insight | `capturing-screenshots` |
| Finishing a phase or any teachable step; the end-to-end writeup; the README | `writing-tutorials` / `writing-readmes` |
| Writing or editing any GitHub Actions workflow in `.github/workflows/` | `cicd-pipelines` |
| Adding/configuring security scanning (SAST, DAST, Trivy, Checkov, Gitleaks, Safety) | `devsecops-scanning` |
| Writing tests, configuring pytest/Karma/Cypress/k6, or enforcing coverage thresholds | `testing-strategy` |
| Configuring linters, formatters, pre-commit hooks, or producing a quality scorecard | `quality-gates` |

> Rule of thumb: **a build/monitoring/remediation action is never "done" until its evidence
> is captured (`capturing-screenshots`) and its narrative is written (`writing-tutorials`).**
> Similarly: **a feature is never "done" until it has tests, passes the quality gates,
> and the security scan is clean.**

---

## 5. Subagents — when to delegate

Defined in `.claude/agents/`. Delegate to keep the main context clean and run work in parallel.

| Agent | Hand off when… |
|-------|----------------|
| `infra-engineer` | Focused Terraform for the foundation and the self-healing plumbing: network, EC2/ASG, ALB, IAM, Lambda, EventBridge, SSM. |
| `observability-engineer` | The monitoring + self-healing intelligence: Prometheus/Grafana/Alertmanager, Golden-Signal dashboards, the Error-Rate alert, the alert→remediation logic, and DevOps Guru. |
| `cicd-engineer` | Building/maintaining GitHub Actions workflows (CI, CD, security, Terraform). Sets up OIDC AWS auth and branch protection. |
| `devsecops-engineer` | Security scanning across all layers: SAST (Bandit, ESLint, CodeQL), secrets (Gitleaks), containers (Trivy), IaC (tfsec+Checkov), SCA (Safety, npm audit), DAST (ZAP). |
| `test-engineer` | Writing/enforcing the test pyramid: pytest unit+integration+contract, Angular unit+E2E (Cypress), k6 load baseline, Lambda remediation unit tests, coverage gates. |
| `quality-gate` | Linting, formatting, pre-commit hooks, mypy, complexity limits, quality scorecard. Configures `pyproject.toml`, `.eslintrc.json`, `.pre-commit-config.yaml`. |
| `docs-scribe` | A phase is functionally complete and needs screenshots gathered + a tutorial chapter written. |
| `platform-reviewer` | Before declaring a phase done — audits least-privilege IAM, idempotent/safe remediation, alert-threshold correctness, secret handling, cost/teardown, and the MTTR/self-healing evidence. |

Typical loop per phase: **plan → `infra-engineer` / `observability-engineer` builds →
`cicd-engineer` wires pipelines → `test-engineer` adds tests → `devsecops-engineer` scans →
`quality-gate` enforces standards → `platform-reviewer` audits → `docs-scribe` documents → commit.**

> Note on the reviewer/agents and destructive or consent-gated steps: subagents will not
> perform irreversible or cost-incurring actions (deletes, enabling billed services) on a
> relayed instruction — surface those to the user for direct confirmation.

---

## 6. Repo conventions

- **Layout:**
  - `apps/` — the monitored application (reused pongapp: Angular + Django).
  - `infra/terraform/modules/` — reusable modules; `envs/prod/` — the single root.
    S3 remote state, native lockfile (no DynamoDB).
  - `chaos/` — the incident-injection script(s).
  - `docs/` — tutorials, the walkthrough script, and `docs/assets/` for screenshots.
- **Region:** `us-east-1` (single region; `var.region`).
- **Naming:** lowercase-kebab for AWS resources, prefix everything `techstream-`.
- **Secrets:** never commit real values. `*.tfvars` with secrets, `.env`, and key files
  are gitignored. Use SSM Parameter Store / Secrets Manager for anything sensitive.
- **Commits:** clear messages, **no AI/model attribution** (no Co-Authored-By, no model
  name, no session trailer).
- **Screenshots:** use `capture_window.ps1` / `capture_tab.ps1` (carried from the prior
  lab) to bridge a Chrome tab to a PNG in `docs/assets/`.
- **Always offer the teardown command** at the end of any provisioning step, and remind
  the user that **DevOps Guru and the ALB/EC2/ASG bill continuously**.

---

## 7. Definition of done (per phase)

- [ ] It works and was verified (command output / screenshot proves it).
- [ ] Tests written and passing: backend ≥70% coverage, frontend unit tests pass, k6 baseline exists.
- [ ] Quality gates pass: Ruff + ESLint clean, pre-commit hooks committed, no CRITICAL lint violations.
- [ ] Security holds: least-privilege IAM, no plaintext secrets, safe/idempotent remediation.
- [ ] DevSecOps scan clean: no CRITICAL findings from Trivy/Checkov/Gitleaks (or documented accepted-risks).
- [ ] CI pipeline passes: all required GitHub Actions checks green on the PR.
- [ ] Evidence captured to `docs/assets/` via `capturing-screenshots`.
- [ ] Tutorial chapter written via `writing-tutorials`, with the "why".
- [ ] For Phase 4 specifically: the self-healing **fired automatically and recovered the
      service**, and the **MTTR was measured** and recorded.
- [ ] `platform-reviewer` pass: least-priv, safe remediation, no leaked secrets, teardown exists.
- [ ] Teardown path stated to the user (including disabling DevOps Guru).
- [ ] Roadmap table (§3) status updated.
