# Phase 3 — Chaos Engineering: Injecting a Controlled Incident

**Date completed:** 2026-06-29
**Script:** `chaos/inject.sh`
**Incident run:** 2026-06-29T11:07:32Z → 11:09:38Z (90 seconds, errors mode)
**Region:** `us-east-1`

---

## Overview

A monitoring stack that has never seen a real incident is untested infrastructure.
Phase 2 built the Golden-Signal dashboard and the `HighErrorRate` alert rule. Phase 3
proves they work by breaking things on purpose.

The discipline here is called chaos engineering: you introduce a known, controlled
failure, observe how the system responds, and use that observation to verify (or
correct) your assumptions about resilience. The key word is *controlled*. The chaos
script is bounded in time, automatically reverses itself, and leaves explicit audit
timestamps so that later phases can measure MTTR precisely.

Phase 3 has two goals:

1. Prove the signal path end-to-end: a code-level fault (nginx returning 500) must
   show up on the Grafana dashboard and fire the `HighErrorRate` alert.
2. Establish a manual-restore baseline MTTR so Phase 4 has something to beat with
   automatic remediation.

---

## What was built

A single shell script, `chaos/inject.sh`, operates via **AWS SSM Run Command** —
it never needs SSH access to the app instances. It supports two modes:

| Mode | What it does | Signal it stresses |
|------|--------------|--------------------|
| `cpu` | Installs `stress-ng` and pegs all CPU cores for the duration | Saturation — CPU Usage % |
| `errors` | Replaces the nginx config to return HTTP 500 for all non-health traffic | Errors — HTTP 5xx Rate % |

The errors mode is the primary mode for Phase 3 and Phase 5. The CPU mode exists as
a secondary incident type and as a setup for the `HighCpuSaturation` alert path.

---

## The signal path — how a 500 becomes a fired alert

Understanding the full chain from the nginx config change to the alert badge matters
because every link is a potential breakage point and a diagnostic handle.

```
chaos/inject.sh
    |
    | AWS SSM Run Command
    v
nginx on each app instance
    |  returns HTTP 500 for / (keeps /api/health/ → 200)
    v
/var/log/nginx/access.log  (new 5xx entries written per request)
    |
    | textfile collector (or nginx exporter) reads access log metrics
    v
Prometheus scrape (every 15s)
    |  evaluates: rate(nginx_http_requests_5xx_total[1m]) / rate(nginx_http_requests_total[1m]) > 0.05
    v
HighErrorRate alert  (pending → firing after 1 evaluation cycle)
    |
    v
Alertmanager  →  Phase 4 webhook / EventBridge
```

The ALB also sees the 5xx responses, but the Prometheus alert is driven by the
nginx-side access log metrics, not ALB access logs. This keeps the alert path
independent of S3 log delivery latency.

---

## Architecture of the chaos script

### Getting the target instances

The script discovers live instances dynamically rather than hardcoding IDs:

```bash
aws autoscaling describe-auto-scaling-groups \
    --auto-scaling-group-names "techstream-prod-asg" \
    --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" \
    --output text
```

Only `InService` instances are targeted. If an instance is draining or warming up, it
is skipped — the chaos applies only to instances that are actively serving traffic.

### Sending commands via SSM

All remote execution goes through `AWS-RunShellScript` documents:

```bash
aws ssm send-command \
    --instance-ids $ids \
    --document-name "AWS-RunShellScript" \
    --parameters "commands=[\"$cmd\"]" \
    --timeout-seconds $((DURATION + 120)) \
    --comment "techstream-chaos-inject"
```

The `send_ssm` function returns the SSM Command ID immediately; a companion
`wait_ssm` function polls `get-command-invocation` every five seconds until all
instances report a terminal status (`Success`, `Failed`, or `TimedOut`). This gives
the script real-time visibility into remote execution without requiring open SSH ports.

### MTTR anchors

The script emits two machine-readable timestamps to stdout:

```
INCIDENT_START 2026-06-29T11:07:32Z  mode=errors  asg=techstream-prod-asg
INCIDENT_END   2026-06-29T11:09:38Z  mode=errors
```

`INCIDENT_START` is printed the moment the chaos nginx config is applied — the first
instant when user requests start returning 500. `INCIDENT_END` is printed after nginx
has been restored and reloaded on all instances. The gap between them is the manually
restored MTTR baseline: **126 seconds** for the 2026-06-29 run.

Phase 4 will shorten this gap by having the alert → EventBridge → Lambda path
automatically restart the service before the chaos script's own restore step fires.

---

## Errors mode — step by step

### Step 1: Back up and deploy the chaos nginx config

```bash
cp /etc/nginx/conf.d/techstream.conf /tmp/techstream.conf.chaos_bak
printf '%s' $CHAOS_B64 | base64 -d > /etc/nginx/conf.d/techstream.conf
nginx -t && nginx -s reload
```

The chaos config returns `500 "chaos injection active"` for every path except two:

- `GET /api/health/` → `200` with a JSON body (ALB health check target)
- `127.0.0.1:8080 /nginx_status` → stub status for the nginx exporter

After reload, nginx immediately starts returning 500s for real user requests while
continuing to pass the ALB health check.

### Step 2: Generate traffic

With the chaos config active, the script fires ~5 requests every 2 seconds at the
ALB root path for the full duration:

```bash
for _ in 1 2 3 4 5; do
    curl -s -o /dev/null --max-time 3 "http://$ALB_DNS/" &
done
wait
sleep 2
```

These are background `curl` calls — they do not block the timing loop. Every request
hits a 500, which writes a `5xx` entry to the nginx access log. The textfile collector
reads those log entries on each Prometheus scrape, driving the error-rate metric up.

Over a 90-second run the script sends approximately 165 requests.

### Step 3: Restore the original config

```bash
cp /tmp/techstream.conf.chaos_bak /etc/nginx/conf.d/techstream.conf
nginx -t && nginx -s reload
```

The original config is restored and nginx reloads. Requests start returning 200 again.
The error-rate metric drops on the next Prometheus scrape cycle. Within two minutes
(the Prometheus evaluation window) the `HighErrorRate` alert resolves automatically.

---

## CPU mode — overview

```bash
./chaos/inject.sh --mode cpu --duration 90
```

The script installs `stress-ng` via `yum` if it is not already present, then runs:

```bash
stress-ng --cpu $(nproc) --timeout ${DURATION}s --metrics-brief
```

`$(nproc)` pins one stress worker to each available CPU core, producing 100%
utilisation across the instance. This drives the **Saturation - CPU Usage %** panel
to its ceiling and can fire the `HighCpuSaturation` alert if sustained for two minutes.

CPU mode is useful for testing the saturation signal path independently of the error
signal, and for simulating memory-leak or runaway-process scenarios without touching
nginx.

---

## Running the script

Prerequisites: AWS CLI configured, the caller's IAM identity has `ssm:SendCommand`
and `autoscaling:DescribeAutoScalingGroups` on the target resources.

```bash
# Errors mode — 90 seconds, with traffic generation:
./chaos/inject.sh --mode errors --duration 90 \
  --alb techstream-prod-alb-1508398100.us-east-1.elb.amazonaws.com

# CPU spike — 90 seconds:
./chaos/inject.sh --mode cpu --duration 90

# Override region or ASG name if needed:
./chaos/inject.sh --mode errors --duration 120 \
  --asg techstream-prod-asg \
  --region us-east-1 \
  --alb <your-alb-dns>
```

The ALB DNS name can also be resolved automatically from Terraform output if you run
the script from the repo root and have the Terraform state available:

```bash
terraform -chdir=infra/terraform/envs/prod output -raw alb_dns_name
```

Pass that value to `--alb` or let the script auto-resolve it.

---

## Incident run results — 2026-06-29

```
INCIDENT_START 2026-06-29T11:07:32Z  mode=errors  asg=techstream-prod-asg
  Both app instances: chaos nginx deployed, 500s active
  ~165 requests sent to ALB over 90 seconds
INCIDENT_END   2026-06-29T11:09:38Z  mode=errors
  nginx restored on both instances
```

**Baseline MTTR (manual restore):** 126 seconds

The error rate reached approximately 95% during the 11:07–11:09 window, well above
the 5% threshold. The `HighErrorRate` alert reached firing state and then resolved
automatically after nginx was restored and the two-minute evaluation window cleared.

---

## Dashboard evidence

### Errors spike and traffic surge

The Grafana dashboard during the incident window:

![Grafana errors panel spiking to ~95% with traffic surge visible](./assets/p3-chaos-errors-spike-01.png)

The Errors panel climbs to ~95%. The Traffic panel shows the curl request surge
alongside it. This is the expected correlation: more traffic, more 5xx entries,
higher error rate.

### Alert firing

The alert rules page showing the `HighErrorRate` alert in firing state during the
incident:

![Prometheus alert rules page showing 1 firing, 1 normal](./assets/p3-alert-fired-01.png)

The badge reads "1 firing | 1 normal". The firing alert is `HighErrorRate`; the
normal alert is `HighCpuSaturation` (not triggered in this run).

### Alert self-resolving after restore

After nginx was restored and the Prometheus evaluation window cleared:

![Alert rules page showing both alerts back to normal](./assets/p3-higherrorrate-firing-expanded-01.png)

Both alerts return to normal state with no human action on the alert itself — the
signal path resolved cleanly because the underlying fault was fixed.

---

## Why these design decisions were made

### 1. Keep `/api/health/` returning 200 during chaos

If the health check endpoint returned 500, the ALB would deregister the instances
from the target group after a few consecutive failures. Deregistered instances receive
no traffic — no traffic means no access-log entries, which means the error-rate metric
stops climbing, which means the alert never fires. The entire observability chain
breaks down.

By keeping `/api/health/` at 200, instances stay `InService`. The ALB continues
routing real requests to them. Those requests hit the `location /` block, return 500,
write to the access log, and drive the metric. The chaos stays observable.

The trade-off is that the ALB "thinks" the service is healthy. In a real production
incident this could mask a genuine outage from the ALB's perspective. For the purposes
of this lab — where the goal is to exercise the Prometheus-based alert path — it is
the correct choice.

### 2. Run `nginx -t` before every `nginx -s reload`

If a malformed config file reaches `nginx -s reload`, nginx refuses to reload and
silently keeps serving requests with the old config. The chaos injection appears to
succeed (the SSM command exits 0) but the 500s never materialise. The error rate
stays at 0. The alert never fires.

Running `nginx -t` first makes the config validation step explicit. If the chaos
config or the restored backup file is malformed, the SSM command fails loudly with a
non-zero exit code. The `wait_ssm` poller reports `Failed` for that instance, and
you know immediately that the injection or restore did not take.

The same guard applies to the restore step. A corrupted backup would otherwise produce
a silent reload failure that leaves the instance stuck serving 500s after the incident
window, which would look like the self-healing failed.

### 3. Base64-encode the chaos nginx config for SSM

AWS SSM Run Command passes the `commands` array as a JSON document. The nginx config
is a multi-line file with curly braces, semicolons, and single quotes — all of which
break JSON string quoting. Embedding the raw config inline in the SSM parameters
field produces an invalid JSON document that the SSM API rejects.

Base64-encoding the config produces a single flat string with no special characters.
The decode step on the remote side is one line:

```bash
printf '%s' "$CHAOS_B64" | base64 -d > /etc/nginx/conf.d/techstream.conf
```

This is the idiomatic approach for sending multi-line file content via SSM. The
alternative — writing the config to a file in S3 and downloading it — adds an S3
dependency and a permissions requirement for no benefit at this scale.

### 4. Why measure MTTR from `INCIDENT_START`

`INCIDENT_START` marks the moment the chaos nginx config is applied and nginx
reloads. From that instant, users hitting any path other than `/api/health/` receive
a 500. This is the beginning of the observable outage — the window that counts toward
customer impact.

`INCIDENT_END` marks the moment nginx has been restored and reloaded on all instances.
From that instant, users receive 200s again.

The gap is the window of degraded service, regardless of whether a human or an
automated system closed it. In Phase 4, the self-healing Lambda will fire during the
chaos window — before the script's own restore step runs — and the gap will shrink.
Comparing the two `INCIDENT_END` timestamps (manual restore vs. auto-heal) is how
MTTR improvement is measured.

Using wall-clock timestamps from the script (rather than deriving them from Prometheus
scrape data) avoids the 15-second scrape-interval quantisation error and gives a
precise, auditable record.

---

## Manual restore procedure

If the script dies mid-run (network interruption, Ctrl+C) before reaching the restore
step, the backup file is on disk on each instance. To restore manually:

```bash
# Find the instance IDs:
aws autoscaling describe-auto-scaling-groups \
    --auto-scaling-group-names techstream-prod-asg \
    --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" \
    --output text

# Run the restore via SSM on each instance:
aws ssm send-command \
    --instance-ids <instance-id> \
    --document-name AWS-RunShellScript \
    --parameters 'commands=["cp /tmp/techstream.conf.chaos_bak /etc/nginx/conf.d/techstream.conf && nginx -t && nginx -s reload && echo RESTORED"]'
```

If the backup file is also missing (e.g., the instance was replaced by the ASG),
the Launch Template user-data script will have installed the correct config on the
new instance already.

---

## Re-run for Phase 5

Phase 5 enables Amazon DevOps Guru on the stack and needs a fresh anomaly to trigger
an insight. The same errors-mode run produces the signal DevOps Guru needs:

```bash
./chaos/inject.sh --mode errors --duration 90 \
  --alb <your-alb-dns>
```

Let the run complete, then wait 5–10 minutes for DevOps Guru to process the anomaly
data. The insight should appear in the DevOps Guru console showing correlated
anomalies across the nginx error metrics and the ALB 5xx count.

Phase 4 (self-healing) will be wired before Phase 5 runs, so the Phase 5 re-run will
also demonstrate the automatic remediation firing and the MTTR shortening — both in
the Grafana dashboard and in the DevOps Guru insight timeline.

---

## What Phase 4 wires up

Phase 3 proved that:

- The chaos script reliably injects a real incident.
- The signal path (nginx log → textfile collector → Prometheus → alert) works end to
  end.
- The `HighErrorRate` alert fires within the 1-minute evaluation window and resolves
  automatically after the fix.
- The manual-restore MTTR baseline is **126 seconds**.

Phase 4 connects the fired alert to an automatic remediation action:

```
HighErrorRate alert (firing)
    |
    v
Alertmanager webhook → EventBridge
    |
    v
EventBridge rule → Lambda (techstream-remediation)
    |
    v
Lambda → SSM Run Command (restart nginx) or ASG scale-out
    |
    v
Service recovers with no human action
```

The MTTR target for Phase 4 is under 60 seconds from `INCIDENT_START` — faster than
the Prometheus alert evaluation window + the Lambda execution latency, achieved by
having the Lambda restart the service immediately on alert receipt rather than waiting
for the two-minute sustained threshold.
