---
name: golden-signal-monitoring
description: Stands up the TechStream monitoring stack (Prometheus + Grafana + Alertmanager) and dashboards the four Golden Signals — Latency, Traffic, Errors, Saturation — for the app behind the ALB. Defines the Error-Rate > 5% alert that triggers self-healing. Use when standing up Prometheus/Grafana/Alertmanager, building Golden-Signal dashboards, instrumenting the app/host with exporters, or writing the alert rules. Objective 1 of the TechStream lab.
---

# Golden-Signal monitoring

The four Golden Signals (Google SRE) are the contract for everything that follows. Every
panel and every alert maps to one of them. This skill stands up the stack and the
dashboard, and defines the alert that triggers self-healing.

## The four signals (and where each comes from here)
- **Latency** — request duration (ALB target response time / app histogram). Watch the
  tail (p95/p99), not just the mean; separate successful vs failed latency.
- **Traffic** — request rate (requests/sec through the ALB / app counter).
- **Errors** — rate of failed requests (HTTP 5xx). **Error Rate = 5xx / total**; this is
  the trigger of record for self-healing at **> 5%**.
- **Saturation** — how "full" the system is (CPU utilisation, memory, run-queue) from
  node_exporter / cloudwatch. The chaos CPU spike shows up here.

## Stack (decision: self-hosted Prometheus + Grafana)
- **Prometheus** scrapes: `node_exporter` (saturation) on the app instances, an app
  `/metrics` endpoint (latency/traffic/errors), and optionally the ALB via CloudWatch
  exporter. Provision it on a small monitoring EC2 (or container) — keep it cheap.
- **Grafana** — one Golden-Signal dashboard, four rows. Provision the dashboard as code
  (JSON / provisioning files) so it's reproducible, not click-built.
- **Alertmanager** — routes the Error-Rate alert onward (to the self-healing path; see
  `self-healing-remediation`).

## The alert rule (trigger of record)
A Prometheus alerting rule: error ratio over a short window > 0.05, `for:` a sustain
period so a single blip doesn't fire. Example shape:
```
sum(rate(http_requests_total{status=~"5.."}[2m]))
  / sum(rate(http_requests_total[2m])) > 0.05
```
Tune the window/`for:` so it's responsive but not flappy. State the threshold and window
in the tutorial and the "why".

## Procedure
1. Instrument the app + host (exporters / `/metrics`).
2. Provision Prometheus + Grafana + Alertmanager (Terraform + provisioning files).
3. Build the four-signal Grafana dashboard as code.
4. Define the Error-Rate > 5% alert and confirm it evaluates against live traffic.
5. Capture the dashboard (`capturing-screenshots`) and write the chapter (`writing-tutorials`).

## Done when
- All four signals are visibly dashboarded against real traffic.
- The Error-Rate > 5% alert exists, is correct (check the expression), and is wired toward
  the remediation path — verified, not just authored.
