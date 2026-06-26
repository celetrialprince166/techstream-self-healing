---
name: self-healing-remediation
description: Wires the TechStream alert to automatic recovery — the Error-Rate > 5% alert routes through Amazon EventBridge to a Lambda function or an SSM Run Command that restarts the web-server service or scales the Auto Scaling Group out, with no human in the loop. Use when connecting an alert to EventBridge, building the remediation Lambda/SSM action, or proving and measuring the recovery (MTTR). Objective 2 of the TechStream lab.
---

# Self-healing remediation

This is the heart of the lab: an incident is detected and **fixed automatically** before an
engineer is paged. You build the path from alert → EventBridge → remediation, then **prove
it fires** and **measure the MTTR**.

## The path
```
Error-Rate > 5% alert  →  (bridge)  →  Amazon EventBridge rule  →  Lambda / SSM Run Command
                                                                     ├─ restart the service (SSM Run Command on the instances)
                                                                     └─ or scale the ASG out (autoscaling:SetDesiredCapacity)
```
- **Recommended wiring:** alert → EventBridge → **Lambda** → it decides and calls **SSM
  Run Command** (restart) and/or **ASG scale-out**. The Lambda is the place for
  RCA-friendly logging and the action choice. (A direct EventBridge → SSM document path is
  simpler but has nowhere for logic — scaffold both, pick per the build.)
- **Bridging a Prometheus alert to EventBridge** (since monitoring is Prometheus, not
  CloudWatch): route Alertmanager → a webhook (Lambda Function URL / API Gateway) that
  `PutEvents` onto an EventBridge bus, OR Alertmanager → SNS → EventBridge Pipe. Keep the
  EventBridge rule as the documented trigger of record either way.

## Non-negotiables
- **Least privilege.** The remediation role can do only `ssm:SendCommand` on the target
  instances and `autoscaling:SetDesiredCapacity`/`UpdateAutoScalingGroup` on the one ASG,
  plus its logs. No `Action:"*"`, no broad resource `*`.
- **Idempotent + safe.** Safe to fire repeatedly; cap scale-out; don't thrash. Don't let the
  auto-fix silently hide a persistent outage — log and (optionally) notify what it did.
- **Observable / RCA-friendly.** Emit a structured log line per remediation (trigger, action
  taken, target, timestamp) so Phase 5's AI-RCA and the MTTR measurement have data.

## Prove it (this is the deliverable)
1. Start the chaos script (note the **incident-start timestamp** it prints).
2. Watch the alert fire → EventBridge → the Lambda/SSM action execute **with no human action**.
3. Confirm the service recovers (Error Rate falls back below threshold; targets healthy).
4. Record the **recovery timestamp** and compute **MTTR = recovery − incident start**.
5. Capture the chain (alert firing, the invocation, the recovered metrics) and write it up.

## Done when
- A real injected incident is recovered **automatically**, the IAM is least-privilege and the
  action idempotent, and the **MTTR is measured and recorded** with evidence.
