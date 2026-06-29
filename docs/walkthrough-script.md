# TechStream Self-Healing System — Live Walkthrough Script

This script guides a 20–30 minute live demo of the complete self-healing system.
The stack must already be deployed (`terraform apply` complete) and the Alertmanager
webhook wired to the Lambda Function URL before starting.

---

## Setup (5 minutes before the audience arrives)

Open four browser tabs:
1. Grafana Golden Signals dashboard — `http://<monitoring-ip>:3000/d/techstream-golden-signals/`
2. Grafana Alert rules — `http://<monitoring-ip>:3000/alerting/list`
3. AWS Console → Lambda → `techstream-prod-remediation` → Monitor tab
4. AWS Console → DevOps Guru → Dashboard

Open two terminal windows:
- **Terminal A** — for the chaos script
- **Terminal B** — for streaming Lambda logs

Pre-run in Terminal B:
```bash
MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/techstream-prod-remediation \
  --follow --region us-east-1
```

Confirm baseline: Grafana Errors panel at 0%, both alert rules in Normal state,
Lambda monitor showing no recent invocations.

---

## Section 1 — The Problem (2 minutes)

> "TechStream's problem is not detecting outages — it's the gap between detection
> and resolution. The service goes down, an alert fires, an engineer wakes up,
> diagnoses the issue, and manually runs a fix. That gap is MTTR. We measured it
> at **126 seconds** when a human does it manually.
>
> This system closes that gap. By the end of this demo, you will see the service
> break and recover **automatically in under 2 minutes** — with no human action
> between the chaos and the recovery."

---

## Section 2 — The Architecture (3 minutes)

Walk through the system diagram (draw on whiteboard or show the ASCII diagram from README):

1. **The application** — nginx on two EC2 instances behind an ALB. The ASG maintains
   desired capacity.
2. **The monitoring layer** — Prometheus scrapes the instances (node_exporter for CPU,
   nginx log exporter for request metrics). Grafana shows the four Golden Signals.
   Alertmanager holds the `HighErrorRate > 5%` rule.
3. **The remediation chain** — when the alert fires, Alertmanager POSTs to a Lambda
   Function URL (the webhook receiver). That Lambda puts an event onto a custom
   EventBridge bus. An EventBridge rule triggers the remediation Lambda, which
   discovers the running instances via the ASG API and sends an SSM Run Command to
   restore the nginx config.
4. **The AI layer** — Amazon DevOps Guru watches CloudWatch metrics (ALB 5xx counts,
   Lambda invocations) and will surface a reactive insight correlating the anomaly
   across all impacted resources.

> "The two observability layers serve different time horizons:
> Prometheus fires in 75 seconds and drives the automated fix.
> DevOps Guru fires in 30–60 minutes and explains *why* it happened."

---

## Section 3 — The Golden Signals Dashboard (3 minutes)

Switch to **Tab 1** (Grafana dashboard).

> "These are Google's four Golden Signals — the minimal set of metrics that tells
> you everything meaningful about a service's health."

Point out each panel:
- **Latency** — ALB probe duration in seconds. We watch the tail (p99) not the mean.
- **Traffic** — nginx connections per second. Baseline here is ~0.2 conn/s.
- **Errors** — HTTP 5xx rate percentage. This is the trigger of record. Right now: 0%.
- **Saturation** — CPU usage on both instances. The chaos `--cpu` mode shows up here.

Switch to **Tab 2** (Alert rules).

> "Two alert rules: `HighErrorRate` — fires when the 5xx rate exceeds 5% for
> 1 minute. And `HighCpuSaturation` — fires when CPU exceeds 80%. Both are Normal
> right now. Watch what happens in 90 seconds."

---

## Section 4 — Inject Chaos (1 minute)

Switch to **Terminal A**. Run:

```bash
bash chaos/inject.sh --mode errors --duration 300
```

> "The chaos script uses SSM Run Command — no SSH — to replace the nginx
> configuration on both instances with a fault config that returns HTTP 500
> for every non-health request. It prints an `INCIDENT_START` timestamp.
> That's our clock start for MTTR."

Note the `INCIDENT_START` timestamp printed to the terminal.

---

## Section 5 — Watch the Alert Fire (90 seconds)

Switch back to **Tab 1** (Grafana dashboard). Refresh every 15 seconds.

> "The Errors panel will start climbing. The 5xx traffic is hitting both instances.
> Prometheus evaluates the alert rule every 15 seconds — it needs to see the rate
> above 5% for a sustained 1-minute window before it fires."

After ~75 seconds, switch to **Tab 2** (Alert rules).

> "There it is — `1 firing` badge on `techstream.golden_signals`. The `HighErrorRate`
> rule transitioned to Firing. Alertmanager will now route this to the webhook."

---

## Section 6 — Watch the Remediation Fire (30 seconds)

Switch to **Terminal B** (Lambda log stream). The structured JSON lines should appear:

```json
{"event":"remediation_triggered","trigger":{"alertname":"HighErrorRate","status":"firing",...}}
{"event":"instances_selected","instances":["i-0002b55a...", "i-0a0b1c..."]}
{"event":"remediation_executed","command_id":"...","instance_count":2}
```

> "Three log lines. First: the remediation Lambda was triggered by EventBridge with
> the HighErrorRate event. Second: it discovered the two running instances by querying
> the ASG — no hardcoded instance IDs. Third: it dispatched the SSM Run Command.
> That command restores the backed-up nginx config, runs `nginx -t` to verify it's
> valid, and does a graceful reload."

Note the `timestamp` field on the third log line. Compute:

> "MTTR = [SSM dispatch time] − [INCIDENT_START]. In our measured run: **105 seconds**.
> 21 seconds faster than the manual baseline — and no engineer needed."

---

## Section 7 — Confirm Recovery (1 minute)

Switch to **Tab 1** (Grafana dashboard).

> "The Errors panel is falling back to 0%. The self-healing fired before the chaos
> script's own cleanup ran. The service is healthy again."

Switch to **Tab 2** (Alert rules).

> "Back to 2 Normal. The `HighErrorRate` alert resolved automatically. Alertmanager
> sent the resolved notification to the webhook."

---

## Section 8 — DevOps Guru (2 minutes)

Switch to **Tab 4** (DevOps Guru Dashboard).

> "DevOps Guru recognized the `techstream` application boundary within minutes of
> being enabled — it grouped the ALB, Lambda functions, and CloudWatch log groups
> into one logical application using the `Project=techstream` resource tag."

> "The reactive insight won't appear instantly — DevOps Guru needs 7–14 days of
> CloudWatch baseline data before its ML model can flag anomalies. But when it does,
> it will correlate the ALB 5xx spike with the Lambda invocation burst and the log
> anomalies, naming the causal chain in one view."

> "The relationship between the two layers: Prometheus heals the symptom in 105 seconds.
> DevOps Guru explains the cause an hour later. You need both — fast automated recovery
> *and* a root-cause explanation to prevent the next occurrence."

---

## Section 9 — The IAM Story (2 minutes, optional for technical audiences)

> "The remediation Lambda has exactly two IAM permissions that matter:
> `ssm:SendCommand` on the `AWS-RunShellScript` document, and `ssm:SendCommand`
> on EC2 instances tagged `Project=techstream`. Nothing else.
>
> We hit a subtle IAM trap building this: you can't put a resource-tag condition
> on an AWS-managed SSM document, because AWS-managed documents have no user tags.
> The condition evaluation fails, and the SendCommand is denied — even if the instance
> condition would pass.
>
> The fix is to split the statement: one statement for the document with no condition,
> one statement for the instances with the tag condition. AWS evaluates both statements
> independently and allows the call when both pass."

---

## Section 10 — Closing (1 minute)

> "To summarise what we built:
>
> 1. Four Golden Signals dashboarded against live traffic.
> 2. A proven self-healing chain that recovered an injected incident in 105 seconds
>    with zero human actions — beating the 126-second manual baseline.
> 3. Amazon DevOps Guru scoped to the stack and ready to surface ML-powered
>    root-cause analysis as the baseline matures.
>
> The entire stack is Terraform, torn down with `terraform destroy`. DevOps Guru,
> the ALB, and the EC2 instances bill per hour — always run the teardown."

---

## Teardown (after the demo)

```bash
cd infra/terraform/envs/prod
terraform destroy -auto-approve
```

Verify DevOps Guru console shows 0 resources after destroy.
