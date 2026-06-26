---
name: chaos-engineering
description: Builds and runs the TechStream chaos script that injects a real incident into the monitored web server — artificially spiking CPU (Saturation) or generating HTTP 500 errors (Errors) — so the Golden-Signal dashboards move and the Error-Rate > 5% alert fires. Use when writing or running the chaos/incident-injection script, or simulating the incident that the self-healing must recover from. Objective 2 of the TechStream lab.
---

# Chaos engineering

You deliberately break the running app in a controlled, reversible way so the rest of the
system — monitoring, alerting, self-healing, AI-RCA — has a real incident to react to. The
script lives in `chaos/`.

## Two injection modes (cover at least these)
- **CPU spike (Saturation)** — peg CPU on the app instance(s), e.g. `stress-ng --cpu N` (or
  a tight busy loop) for a bounded duration. Shows up on the Saturation signal and on host
  metrics; can drive latency up too.
- **HTTP 500s (Errors)** — make the app return 5xx for a window. Either hit a fault-injection
  endpoint/flag on the app, or drive load against a route known to error, so the **Error
  Rate climbs past 5%** and the alert fires. This is the path that triggers self-healing.

## Principles
- **Controlled and reversible.** Always bounded by a duration or an explicit stop; the
  script must clean up after itself (kill the stressor, clear the fault flag). Never leave
  the app degraded.
- **Targeted.** Hit the intended instance/service only; parameterise the target (ALB DNS,
  instance id, intensity, duration).
- **Observable.** Print start/stop timestamps — these anchor the **MTTR** measurement in
  Phase 4 (incident start → automatic recovery).
- **Safe to re-run.** Phase 5 re-runs it for the DevOps Guru insight.

## Procedure
1. Write `chaos/` script(s) with a CPU mode and a 500-error mode, both bounded + reversible,
   both printing timestamps.
2. Dry-run against the live app; confirm the Golden-Signal dashboards visibly move.
3. Confirm the Error-Rate > 5% alert fires from the 500-error mode.
4. Capture the dashboards mid-incident (`capturing-screenshots`); document the script and
   how to run it (`writing-tutorials`).

## Done when
- Running the script reliably moves the signals and fires the Error-Rate alert, and the app
  returns to healthy on its own (or via the self-healing built in Phase 4) afterwards.
