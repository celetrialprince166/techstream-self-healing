# NEXT-LAB — Start here

You are the AI agent picking up this lab. This repo is **scaffolded, not built**: it
carries a reusable framework (agents, skills, Terraform patterns, screenshot tooling) and
the application codebase from a prior lab, plus stubs for everything new. Your job is to
execute the build, phase by phase.

## How to start
1. Read **`AGENTS.md`** — the operating contract, the locked architecture decisions, the
   phase roadmap (§3), and the skill-routing table (§4). Invoke skills automatically.
2. Begin at **Phase 1** (Foundation). Follow the per-phase loop:
   **plan → `infra-engineer` / `observability-engineer` builds → `platform-reviewer`
   checks → `docs-scribe` documents → commit.**
3. Every phase ends with captured evidence + a tutorial chapter, then a teardown reminder.
   Phase 4's self-healing must be **proven** (real incident → automatic recovery) and its
   **MTTR measured** — the way the prior lab proved and timed its DR drill.
4. Confirm before any irreversible or billed action (e.g. enabling DevOps Guru).

## What is already here (carried from `fincorp-immutable-dr`)
- **Framework:** `AGENTS.md`, `CLAUDE.md`, 4 subagents (`infra-engineer`,
  `observability-engineer`, `docs-scribe`, `platform-reviewer`).
- **Skills (ready):** `provisioning-aws-infra`, `containerizing-services`,
  `capturing-screenshots`, `writing-tutorials`, `writing-readmes`.
- **Skills (stubs to flesh out as you use them):** `golden-signal-monitoring`,
  `chaos-engineering`, `self-healing-remediation`, `ai-rca-devops-guru`.
- **Terraform:** `modules/network` and `modules/ecr` carried (adapt network to add a
  public subnet + IGW for the ALB); empty module dirs to build:
  `compute`, `alb`, `monitoring`, `eventbridge`, `lambda`, `ssm`, `devops-guru`, `sns`.
  `envs/prod/` has the root scaffold (providers, backend, wiring commented per phase).
- **App:** `apps/` (Angular + Django) — the monitored "web server".
- **Tooling:** `capture_window.ps1`, `capture_tab.ps1` (screenshot bridge), `.gitignore`.
- **Empty:** `chaos/` (write the incident-injection script here in Phase 3).

## First setup step (remote state)
The S3 state bucket is bootstrapped once with the CLI before `terraform init`; set its
name in `infra/terraform/envs/prod/backend.tf`. See `provisioning-aws-infra`.

---

## The task brief (verbatim)

### The "Self-Healing" system — TechStream
**Scenario:** TechStream wants to reduce their Mean Time To Resolution (MTTR). They want a
system that not only monitors their application but automatically detects anomalies and
attempts to fix them before waking up an engineer.

**Objectives**
- Implement "Golden Signal" monitoring
- Simulate an incident and trigger an automated remediation (self-healing)
- Use AI/ML for root cause analysis (simulated)

**Instructions**

1. **Monitoring stack** — Deploy an application (e.g. a buggy web server) and set up
   monitoring (CloudWatch or Prometheus/Grafana). Dashboard the Golden Signals:
   Latency, Traffic, Errors, Saturation.
   *(Decision for this repo: Prometheus + Grafana.)*

2. **Anomaly injection** — Create a "Chaos Script" that artificially spikes CPU or
   generates HTTP 500 errors on the web server.

3. **Alerting and remediation** — Configure a CloudWatch Alarm (or Prometheus Alert) that
   triggers when **Error Rate > 5%**. Connect this alarm to an **EventBridge** rule.
   Target a **Lambda Function or SSM Run Command** that automatically restarts the web
   server service or scales the ASG out.
   *(Decision for this repo: EC2 + Auto Scaling Group; scaffold both Lambda and SSM and
   choose the wiring during the build — recommended alert → EventBridge → Lambda →
   SSM/ASG.)*

4. **AI analysis** — Enable Amazon DevOps Guru (or similar trial) on the stack. Trigger
   the chaos script again and export the DevOps Guru insight showing the anomaly
   correlation.
