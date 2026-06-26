---
name: ai-rca-devops-guru
description: Enables AI/ML root-cause analysis for TechStream with Amazon DevOps Guru on the stack, re-runs the chaos incident, and exports the DevOps Guru insight showing the anomaly correlation. Use when enabling DevOps Guru, triggering it with the chaos script, or exporting/interpreting an insight. Objective 3 of the TechStream lab. Note: DevOps Guru bills per analyzed resource — treat enabling it as a cost + consent action.
---

# AI root-cause analysis (Amazon DevOps Guru)

The final objective: let AWS's ML correlate the anomaly for you, the way it would on a real
on-call, and export the insight as evidence.

## Cost + consent first
**DevOps Guru bills per AWS resource analyzed** (and the chaos drives metrics). Before
enabling it, surface the cost to the user and get a direct go-ahead. Always include
**disabling DevOps Guru** in the teardown.

## Procedure
1. **Scope it.** Enable DevOps Guru with coverage limited to this stack — by CloudFormation
   stack or, cleaner here, by a **resource tag** (e.g. `techstream:devops-guru = on`) so it
   analyzes only the lab's resources, not the whole account.
2. **Give it a baseline.** DevOps Guru needs some normal traffic to learn before it can flag
   an anomaly — let the app run under steady load for a while first.
3. **Trigger.** Re-run the `chaos-engineering` script (CPU spike / HTTP 500s) to create the
   anomaly.
4. **Read the insight.** When DevOps Guru raises a reactive insight, capture the **anomaly
   correlation** — the grouped metrics/events, the affected resources, and any recommended
   remediation it surfaces.
5. **Export.** Export/screenshot the insight (console, or `aws devops-guru describe-insight`
   / `list-anomalies-for-insight`) into `docs/assets/` as the evidence artifact.

## Framing for the docs
DevOps Guru complements the self-healing, it doesn't replace it: the remediation already
fixed the symptom fast (low MTTR); DevOps Guru explains *why* it happened so the
underlying bug can be addressed. State that relationship in the tutorial.

## Done when
- DevOps Guru is enabled (scoped to the stack, with user consent on cost), an insight from
  the re-run chaos is captured showing the anomaly correlation, and the teardown step to
  disable it is documented.
