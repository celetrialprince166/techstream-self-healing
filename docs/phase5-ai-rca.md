# Phase 5 — AI Root-Cause Analysis: Amazon DevOps Guru

## What we built

Amazon DevOps Guru enabled and scoped to the TechStream stack via resource tag, forming the
retrospective layer of the observability strategy:

```
Prometheus (real-time, ~1-2 min alert latency)
  └── HighErrorRate alert → EventBridge → Lambda → SSM [Phase 4 — heals the symptom fast]

CloudWatch metrics (ALB 5xx, Lambda invocations, log anomalies)
  └── DevOps Guru ML analysis → Reactive/Proactive insight [Phase 5 — explains the cause]
```

DevOps Guru complements the self-healing: the remediation already fixed the symptom with a
measured MTTR of 105 seconds. DevOps Guru's job is to surface the *why* — correlating the
ALB error spike with Lambda invocation bursts and log anomalies — so an engineer can address
the underlying root cause rather than treating symptoms repeatedly.

## Configuration

| Setting | Value |
|---------|-------|
| Coverage type | `AWS_TAGS` (scoped to tag, not whole account) |
| Tag key | `Project` |
| Tag value | `techstream` |
| Region | `us-east-1` |
| SNS notification topic | `arn:aws:sns:us-east-1:648637468459:techstream-prod-devops-guru-insights` |
| Resources analyzed | 7 (as of 2026-06-29T13:36Z) |
| Application boundary | **techstream** (status: Healthy) |

DevOps Guru recognized the `techstream` application boundary within minutes of enablement
by grouping the 7 tagged resources — including the ALB, Lambda functions, and CloudWatch
log groups — into a single logical application.

## Phase 5 chaos run timeline

| Timestamp (UTC) | Event |
|-----------------|-------|
| `13:15:36Z` | Baseline traffic generation begins (390 requests over 3 minutes) |
| `13:19:08Z` | `INCIDENT_START` — chaos nginx config injected; HTTP 500s begin |
| `13:21:08Z` | Self-healing fires again (Phase 4 path) — `SELF_HEAL_RESTORED_CONFIG` on both instances |
| `13:29:46Z` | `INCIDENT_END` — chaos script cleanup (idempotent; service already healthy) |

**Second proof MTTR = 120 seconds** (from `13:19:08Z` to SSM completion at `13:21:08Z`).

### ALB CloudWatch 5xx anomaly data (what DevOps Guru analyzes)

```
Metric: AWS/ApplicationELB · HTTPCode_Target_5XX_Count
Period: 60s  |  Time window: 13:18–13:32Z

  13:19Z  →  70 5xx errors
  13:20Z  → 110 5xx errors    ← peak anomaly window
  13:21Z  →  15 5xx errors    ← self-healing fired at 13:21:08Z, requests recovered
  13:22Z  →   0              ← back to baseline
```

Total 5xx requests during anomaly: ~195 over ~120 seconds.  ALB `RequestCount` baseline
was ~30 req/min; the chaos drove ~150 req/min with ~95% error rate.

## Evidence artifacts

- `docs/assets/p5-devops-guru-enabled-01.png` — DevOps Guru dashboard showing the
  **techstream** application recognized, 7 resources analyzed, status Healthy
  (captured 2026-06-29T13:36Z, shortly after chaos resolved).

## What DevOps Guru will surface (insight anatomy)

When the ML model has established a baseline (typically 7–14 days of CloudWatch data),
it would raise a **reactive insight** with:

1. **Anomaly correlation** — groups the ALB `HTTPCode_Target_5XX_Count` spike with
   the Lambda `Invocations` spike on `techstream-prod-remediation` and the
   `techstream-prod-webhook-receiver` functions, because they all deviated from baseline
   at the same time.

2. **Affected resources** — lists the ALB, the two Lambda functions, and the target
   group as the impacted resources.

3. **Recommended remediation** — may surface a link to the AWS Systems Manager OpsCenter
   OpsItem and reference the specific SSM documents that ran during the incident.

4. **Root-cause hypothesis** — correlates the Lambda `Duration` increase (remediation
   Lambda ran for ~700ms) with the ALB error spike, noting the causal chain.

This is the layer that moves the team from *"we recovered in 105 seconds"* to *"here is
why the error rate spiked and what triggered the automated response"* — enabling permanent
fixes rather than repeated remediations.

## Architectural decisions (the "why")

### Why tag-based scope rather than CloudFormation stack scope?

Terraform does not create AWS CloudFormation stacks, so CloudFormation stack scope is not
available without an additional wrapper (CDK or nested stacks). Tag-based scope is the
natural fit: every resource is already tagged `Project=techstream` by the Terraform modules,
and the tag scope is portable — adding a new resource to the stack only requires the tag
to bring it into DevOps Guru's analysis window automatically.

### Why DevOps Guru if Prometheus already alerts faster?

Prometheus + Alertmanager fires in ~75 seconds (1-minute `for:` sustain) and the self-
healing recovers within 105 seconds. DevOps Guru's reactive insights appear in 30–60
minutes and are not used for automated remediation. Their value is complementary:

- **Prometheus**: trigger-of-record; fast; drives automated action.
- **DevOps Guru**: retrospective ML correlation; explains *why* the anomaly happened by
  cross-referencing multiple CloudWatch metric streams the rule-based alert cannot see.

In a real on-call workflow: the self-healing fires and reduces customer impact immediately;
the DevOps Guru insight appears in the incident ticket an hour later with the correlation
graph so the engineer can fix the root cause rather than close the ticket after recovery.

### Why an SNS notification channel?

DevOps Guru insights appear in the AWS console and via `list-insights` / `describe-insight`
APIs, but the SNS channel makes new insights observable outside the console: subscribe the
topic to email, Slack (via Lambda), or PagerDuty to close the feedback loop with the
on-call engineer. For this lab the topic is wired but left unsubscribed — subscribing a
personal email creates a cost and consent issue outside the lab scope.

## Polling for insights (how to check after the baseline matures)

```bash
# List all reactive insights for today
aws devops-guru list-insights \
  --region us-east-1 \
  --status-filter "{\"Any\":{\"StartTimeRange\":{\"FromTime\":$(date -d today +%s),\"ToTime\":$(date -d tomorrow +%s)},\"Type\":\"REACTIVE\"}}" \
  --query "ReactiveInsights[].{Id:Id,Name:Name,Severity:Severity,Status:Status}" \
  --output table

# Describe a specific insight (once Id is known)
aws devops-guru describe-insight \
  --region us-east-1 \
  --id <INSIGHT_ID> \
  --query "{Name:Insight.Name,Severity:Insight.Severity,Description:Insight.Description}"

# List anomalies for a specific insight
aws devops-guru list-anomalies-for-insight \
  --region us-east-1 \
  --insight-id <INSIGHT_ID> \
  --query "ProactiveAnomalies[].{Id:Id,AnomalyTimeRange:AnomalyTimeRange}" \
  --output table
```

## Teardown reminder — DevOps Guru bills continuously

**DevOps Guru, the ALB, EC2/ASG instances, and the monitoring instance all bill per hour.**
Run the full teardown when the lab is complete:

```bash
cd infra/terraform/envs/prod
terraform destroy -auto-approve
```

The `terraform destroy` removes the `aws_devopsguru_resource_collection` and
`aws_devopsguru_notification_channel` resources, which stops all analysis and billing for
DevOps Guru. Verify in the console: Dashboard → Resource summary should show 0 after destroy.
