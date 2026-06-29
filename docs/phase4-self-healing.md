# Phase 4 — Self-Healing: Alert → EventBridge → Lambda → SSM

## What we built

A fully automated remediation path that detects a service anomaly through Prometheus
alerts and recovers the service **with no human action**.  The chain:

```
Prometheus ──scrapes──> app instances
    │
    └──alert rule──> Alertmanager (HighErrorRate > 5% for 1 min)
                          │
                          └──webhook──> Lambda Function URL (webhook-receiver)
                                              │
                                              └──PutEvents──> EventBridge custom bus
                                                                    │
                                                              EventBridge rule
                                                                    │
                                                              Lambda (remediation)
                                                                    │
                                                          SSM Run Command
                                                          (nginx config restore)
                                                                    │
                                                              Service recovered ✓
```

## The proof

| Timestamp (UTC) | Event |
|-----------------|-------|
| `2026-06-29T11:50:18Z` | `INCIDENT_START` — chaos nginx config injected on both instances; all non-health requests return HTTP 500 |
| `11:51:51Z` | Prometheus alert `HighErrorRate` fires (`startsAt` from Lambda log); alert has been pending for 1 minute |
| `11:52:02Z` | Alertmanager fires webhook → `webhook-receiver` Lambda → EventBridge `PutEvents` |
| `11:52:03Z` | `remediation` Lambda triggered by EventBridge rule; discovers `i-0002b55a345098817` + `i-0a0b1cb153a0493a9` |
| `11:52:03Z` | SSM Run Command dispatched (`0d8a25ee-557f-44ea-b3db-bdbd938f70e9`) — both instances: `SELF_HEAL_RESTORED_CONFIG` |
| `11:56:02Z` | Chaos script's own cleanup runs (redundant — service was already healthy for 4 minutes) |

**MTTR = 11:52:03 − 11:50:18 = 105 seconds**  
Phase 3 manual baseline: 126 seconds  
Improvement: **21 seconds faster, zero human actions**

## Evidence

- `docs/assets/p4-grafana-spike-and-recovery-01.png` — Grafana Errors panel: spike to ~65% at ~11:53,
  drops to 0% after automated recovery; the mountain shape is the incident arc.
- `docs/assets/p4-alertmanager-resolved-01.png` — Alertmanager UI showing the resolved state after
  auto-recovery.
- `docs/assets/p4-lambda-invocations-01.png` — Lambda monitoring showing invocation count spikes
  for `techstream-prod-remediation` during the incident window.

### Lambda log (key lines — verbatim)

```json
{"event":"remediation_triggered","trigger":{"alertname":"HighErrorRate","status":"firing",
 "labels":{"alertname":"HighErrorRate","component":"techstream-app","severity":"critical"},
 "startsAt":"2026-06-29T11:51:51.125Z"},"asg":"techstream-prod-asg",
 "timestamp":"2026-06-29T11:52:02.818592+00:00"}

{"event":"instances_selected","instances":["i-0002b55a345098817","i-0a0b1cb153a0493a9"]}

{"event":"remediation_executed","action":"nginx_config_restore_or_restart",
 "instances":["i-0002b55a345098817","i-0a0b1cb153a0493a9"],
 "ssm_command_id":"0d8a25ee-557f-44ea-b3db-bdbd938f70e9",
 "timestamp":"2026-06-29T11:52:03.494152+00:00"}
```

### SSM Run Command output (both instances)

```
SELF_HEAL_RESTORED_CONFIG 2026-06-29T11:52:03Z
nginx: the configuration file /etc/nginx/nginx.conf syntax is ok
nginx: configuration file /etc/nginx/nginx.conf test is successful
```

## What was deployed

### Module: `infra/terraform/modules/remediation/`

| Resource | Purpose |
|----------|---------|
| `aws_cloudwatch_event_bus.techstream` | Custom EventBridge bus — only our webhook receiver puts events here; isolated from the default bus |
| `aws_lambda_function.webhook` + `aws_lambda_function_url.webhook` | Receives Alertmanager POST payloads; filters for `HighErrorRate firing` → `PutEvents` |
| `aws_lambda_function.remediation` | Triggered by EventBridge; discovers ASG instances at runtime; dispatches SSM Run Command |
| `aws_cloudwatch_event_rule.high_error_rate` | Matches `source=techstream.alerts` + `detail-type=HighErrorRate` only |
| `aws_iam_role_policy.remediation` | Least-privilege: `ssm:SendCommand` on tagged instances + one ASG, CloudWatch Logs only |

### Alertmanager update

`/etc/alertmanager/alertmanager.yml` receiver changed from stub (`localhost:9099`) to the
Lambda Function URL:

```
https://zoutktodtvo6sblwexf3rxdtz40vmvbd.lambda-url.us-east-1.on.aws/
```

## Architectural decisions (the "why")

### Why Alertmanager webhook → Lambda, not Alertmanager → SNS → EventBridge?

The webhook path is simpler (one hop less) and Alertmanager's native `webhook_configs`
already handles retry, batching, and resolve notifications. Adding SNS as an intermediate
broker would mean managing a subscription, a topic policy, and a transformation step with
no benefit. The Lambda Function URL (with `NONE` auth) gives us the same public HTTPS
endpoint SNS would, without the extra AWS resources.

### Why a custom EventBridge bus rather than the default bus?

The default bus receives many AWS service events (EC2 state changes, CloudTrail audit
events). A custom bus scopes our rule to only events we explicitly put there, so there is
no risk of accidentally matching or routing AWS system events, and the IAM (`events:PutEvents`)
can be locked to this one bus ARN.

### Why split the SSM SendCommand IAM into two statements (document + instance)?

When a single policy statement covers both the SSM document ARN and the EC2 instance ARN
with a tag-based condition (`ssm:resourceTag/Project`), AWS evaluates the condition
**per resource**. AWS-managed documents (`::document/AWS-RunShellScript`) carry no user
tags, so the condition cannot be satisfied for the document resource and the permission is
denied. Splitting into two statements — one for the document (no condition) and one for
the instance (tag condition) — achieves least-privilege without the evaluation paradox.

### Why restore the config backup rather than restart nginx?

`systemctl restart nginx` reloads nginx with whatever config is currently on disk. If
the config was modified by the chaos script to return 500s, a restart leaves it returning
500s. The remediation Lambda checks for `/tmp/techstream.conf.chaos_bak` (placed there by
`inject.sh`) and restores it, then signals a graceful reload. In a production system, the
"known-good config" would come from SSM Parameter Store, an S3 config bucket, or a
configuration-management system — not a local backup — but the pattern is identical.

### Why is the remediation idempotent?

`cp backup conf && nginx -t && nginx -s reload` is idempotent: running it on an already-
healthy instance is harmless (the config is already correct, `nginx -t` passes, the reload
is a no-op). This is required by the AGENTS.md prime directive because EventBridge can
deliver events more than once (at-least-once delivery) and Alertmanager will re-fire the
alert every `repeat_interval` (1 hour) as long as the metric stays above threshold.

## Running the proof yourself

```bash
# Inject 5 minutes of errors (alert fires at ~T+75s, Lambda heals at ~T+105s)
./chaos/inject.sh --mode errors --duration 300 \
  --alb techstream-prod-alb-1508398100.us-east-1.elb.amazonaws.com

# Watch the Lambda log in real time
MSYS_NO_PATHCONV=1 aws logs tail \
  /aws/lambda/techstream-prod-remediation \
  --follow --format short --region us-east-1

# Verify SSM command on a specific instance
aws ssm get-command-invocation --region us-east-1 \
  --command-id <SSM_CMD_ID> --instance-id <INSTANCE_ID> \
  --query "[Status, StandardOutputContent]" --output text
```

## Teardown reminder

The following resources bill continuously — run teardown when the lab is complete:

```bash
cd infra/terraform/envs/prod
terraform destroy -auto-approve
```

Resources with continuous cost: EC2/ASG instances, ALB (per LCU-hour), monitoring EC2,
Lambda (free tier applies, but event bus does not), CloudWatch log retention.
**DevOps Guru (Phase 5) also bills per resource analyzed — disable it in teardown.**
