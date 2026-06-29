# Phase 2 — Golden-Signal Monitoring: Prometheus, Grafana, and Alertmanager

**Date completed:** 2026-06-29
**Monitoring instance:** `35.153.53.108`
**Terraform resources added:** monitoring module (EC2 instance, IAM role + profile, security group)
**Region:** `us-east-1`

---

## Overview

Phase 1 proved that the application runs and the ALB routes traffic correctly. Phase 2
answers a harder question: when something goes wrong, how do you know, and how do you
know it fast enough to respond automatically?

The answer is the four Golden Signals, a framework from Google's Site Reliability
Engineering book. Every meaningful failure in a web system shows up as a change in at
least one of these four dimensions:

| Signal | Question it answers |
|--------|---------------------|
| **Latency** | Are requests taking longer than normal? |
| **Traffic** | How much work is the system doing right now? |
| **Errors** | What fraction of requests are failing? |
| **Saturation** | How close is the system to its capacity ceiling? |

This phase deploys a self-hosted monitoring stack that instruments all four signals,
displays them in a live Grafana dashboard, and defines the two alert rules that the
Phase 4 self-healing path depends on. By the end of this phase, every component needed
to detect an incident is in place and confirmed working.

---

## What was built

A single `t3.small` EC2 instance in the public subnet runs four services, each as a
dedicated `systemd` unit:

| Service | Version | Port | Role |
|---------|---------|------|------|
| Prometheus | 2.53.2 | 9090 | Scrapes all targets; evaluates alert rules |
| Grafana | 11.1.0 | 3000 | Serves the Golden Signals dashboard |
| Alertmanager | 0.27.0 | 9093 | Routes fired alerts to receivers (Phase 4 wires the webhook) |
| Blackbox exporter | 0.25.0 | 9115 | HTTP probes the ALB health endpoint every 15s |

The monitoring instance sits in the same public subnet as the ALB. It uses IAM
instance profile credentials (never long-lived access keys) to call the EC2 API for
service discovery.

---

## Architecture

```
Internet
   |
   ▼
Monitoring EC2 (public subnet, port 3000 open)
  |  Grafana reads Prometheus over localhost
  |
  +---> Prometheus (:9090)
          |   evaluates alert_rules.yml every 15s
          |   sends firing alerts to localhost:9093
          |
          +---> Alertmanager (:9093) -----> webhook-stub (:9099)
          |                                 (replaced in Phase 4)
          |
          |  scrape targets (EC2 SD by tag Project=techstream)
          |
          +---> node_exporter (:9100) on each app instance
          |       CPU, memory, disk, textfile collector (error counts)
          |
          +---> nginx-prometheus-exporter (:9113) on each app instance
          |       nginx connections/s (Traffic signal)
          |
          +---> Blackbox exporter (:9115) on localhost
                  probes http://<ALB_DNS>/api/health/ every 15s (Latency signal)
```

The app instances are in private subnets. The monitoring instance reaches them over
their private IPs — this works because both are in the same VPC. The security group on
the app instances already allows port 9100 and 9113 ingress from the VPC CIDR (placed
in Phase 1 so no instance refresh was needed here).

---

## Signal implementation details

### Signal 1: Latency

**Source:** Blackbox exporter HTTP probe
**Metric:** `probe_duration_seconds{job="blackbox_http"}`
**Dashboard panel title:** "Latency - ALB Probe Duration (s)"

The Blackbox exporter fires an HTTP GET to `http://<ALB_DNS>/api/health/` every 15
seconds. The `probe_duration_seconds` metric records the wall-clock time from the
moment the TCP connection is opened until the full response body is received.

This measures the path the user actually experiences: DNS (resolved once at scrape
time), TCP handshake, ALB routing, backend processing, and response delivery. A spike
here means users are waiting longer.

### Signal 2: Traffic

**Source:** nginx-prometheus-exporter 1.3.0 on port 9113 of each app instance
**Metric:** `sum(rate(nginx_connections_accepted[1m]))`
**Dashboard panel title:** "Traffic - nginx Connections/s"

nginx-prometheus-exporter reads the nginx stub status page (`/nginx_status`) and
exports connection-level counters. The `nginx_connections_accepted` counter is the
cumulative total of accepted connections; `rate()` over a 1-minute window converts it
to connections per second.

One practical detail: nginx-prometheus-exporter 1.3.0 exports `nginx_connections_accepted`
as a gauge-like counter rather than a `_total` suffixed counter. The correct metric
name is `nginx_connections_accepted` (no `_total`). This was confirmed during Phase 2
and the dashboard JSON was corrected accordingly. A peer review of any dashboard that
uses this exporter should double-check the metric name against the version deployed.

### Signal 3: Errors

**Source:** textfile collector on each app instance (written by a 15-second systemd
timer that parses `/var/log/nginx/access.log`)
**Metric:** `(sum(rate(techstream_http_requests_total{status="5xx"}[2m])) / (sum(rate(techstream_http_requests_total[2m]))+0.001))*100`
**Dashboard panel title:** "Errors - HTTP 5xx Rate %"

The panel renders the fraction of HTTP requests that returned a 5xx response, expressed
as a percentage. The `+0.001` denominator guard prevents a divide-by-zero when the
application is idle. Color thresholds mark yellow at 2% and red at 5% — the Phase 4
alert fires when this metric stays above 5% for one minute.

### Signal 4: Saturation

**Source:** node_exporter 1.8.2 with textfile collector
**Metric:** `100-(avg by(instance)(rate(node_cpu_seconds_total{mode="idle"}[2m]))*100)`
**Dashboard panel title:** "Saturation - CPU Usage %"

CPU saturation is the complement of idle time. The `by(instance)` aggregation keeps
one line per app instance in the panel, so you can see which instance is under load.
The Phase 3 chaos script spikes CPU; this panel is where that spike appears first.

---

## Alert rules

Both rules live in `/etc/prometheus/alert_rules.yml` under the group
`techstream.golden_signals`. Prometheus evaluates them on the same 15-second
`evaluation_interval` as scraping.

### HighErrorRate (the Phase 4 trigger)

```yaml
- alert: HighErrorRate
  expr: |
    (sum(increase(techstream_http_requests_total{status="5xx"}[2m]))
     / (sum(increase(techstream_http_requests_total[2m])) + 1)) > 0.05
  for: 1m
  labels:
    severity: critical
    component: techstream-app
  annotations:
    summary: "HTTP error rate exceeds 5%"
    description: "5xx fraction above 5% for 1m - Phase 4 remediation should fire"
    runbook: "EventBridge -> Lambda -> SSM restart or ASG scale-out"
```

When this alert fires, Alertmanager routes it to the webhook receiver. In Phase 4 that
webhook will be the EventBridge endpoint that kicks off the remediation Lambda.

### HighCpuSaturation

```yaml
- alert: HighCpuSaturation
  expr: |
    100 - (avg by(instance)(rate(node_cpu_seconds_total{mode="idle"}[2m])) * 100) > 80
  for: 2m
  labels:
    severity: warning
    component: techstream-app
  annotations:
    summary: "CPU above 80% on {{ $labels.instance }}"
    description: "CPU is {{ printf \"%.1f\" $value }}%"
```

This rule is a warning rather than a critical. The Phase 3 chaos script targets CPU
saturation, so this rule is the early-warning signal that the chaos is working as
intended. The 2-minute `for:` window is slightly longer than HighErrorRate's 1-minute
window because CPU spikes from legitimate traffic bursts are common and transient;
sustained saturation above 80% for two minutes is more indicative of a real problem.

The Alertmanager inhibit rule suppresses the `warning` from HighCpuSaturation on an
instance where a `critical` from HighErrorRate is already firing — you do not need both
alerts in your face during an active incident.

---

## Terraform: how it is wired

The monitoring stack is a single module at `infra/terraform/modules/monitoring/`.
It is called from the environment root at `infra/terraform/envs/prod/main.tf`:

```hcl
module "monitoring" {
  source           = "../../modules/monitoring"
  name_prefix      = local.name_prefix
  vpc_id           = module.network.vpc_id
  public_subnet_id = module.network.public_subnet_ids[0]
  vpc_cidr         = module.network.vpc_cidr
  alb_dns          = module.alb.alb_dns_name
}
```

The `alb_dns` variable is injected at apply time — Terraform replaces the `__ALB_DNS__`
placeholder in `prometheus.yml` using `sed` in the user_data script. This means the
Prometheus blackbox probe target is always consistent with the actual ALB, even if the
ALB DNS name changes between environments.

### IAM: least-privilege design

The monitoring role gets two grants and nothing else:

1. **`AmazonSSMManagedInstanceCore`** (AWS managed policy) — allows SSM Session Manager
   access so the instance can be reached without an SSH key or open port 22.
2. **Inline policy `PrometheusEC2SD`** — a single `ec2:DescribeInstances` allow on `*`.
   The `*` resource is not a wildcard over-grant here: AWS does not support
   resource-level restrictions for `Describe*` API calls. The effective blast radius is
   read-only metadata about EC2 instances in the same account. No writes, no
   modifications, no cross-service actions.

### Security group: split ingress by trust level

| Port | Protocol | Source | Reason |
|------|----------|--------|--------|
| 3000 | TCP | `0.0.0.0/0` | Grafana dashboard must be reachable from the engineer's browser |
| 9090 | TCP | VPC CIDR | Prometheus UI accessible for debugging from within the VPC; not needed from the internet |
| 9093 | TCP | VPC CIDR | Alertmanager UI accessible within the VPC; Phase 4 Lambda calls it over the VPC |
| All  | All | `0.0.0.0/0` | Outbound: EC2 SD API calls, scraping private-subnet instances, package downloads |

Prometheus port 9090 is not internet-facing. If you need to view the Prometheus UI
during development, use SSM Session Manager port forwarding:

```bash
aws ssm start-session \
  --target <monitoring-instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["9090"],"localPortNumber":["9090"]}'
```

Then open `http://localhost:9090` in your browser.

### Grafana admin credential

The Grafana admin password is passed as a sensitive Terraform variable
(`var.grafana_admin_password`) and stored as an AWS SSM Parameter Store SecureString
at `/<name_prefix>/grafana/admin-password`. The EC2 instance fetches it at startup
via `aws ssm get-parameter --with-decryption` and writes it into the systemd drop-in
(`/etc/systemd/system/grafana-server.service.d/override.conf`) as the
`GF_SECURITY_ADMIN_PASSWORD` environment variable. It never appears in any committed
file.

To supply the password:

- **Recommended:** set the `TF_VAR_grafana_admin_password` environment variable before
  running `terraform apply`.
- **Alternative:** add `grafana_admin_password = "..."` to a gitignored `.tfvars` file
  (e.g. `prod.auto.tfvars`) and pass it with `-var-file`.

To change the password after launch, update the SSM parameter value in the AWS Console
or via `aws ssm put-parameter --overwrite ...`, then re-run `terraform apply` to
re-create the instance (user_data re-runs on replacement) or run
`aws ssm send-command` targeting the instance to re-fetch and reload the drop-in.

---

## Evidence: screenshots captured at time of build

### Golden Signals dashboard — all four panels with live data

![TechStream Golden Signals dashboard showing all four live panels](./assets/p2-golden-signals-dashboard-01.png)

All four panels are rendering time-series data from real targets. This screenshot was
captured with the monitoring stack confirmed healthy (all five Prometheus targets `up`)
and no incident running. The Errors panel shows a flat line near zero and the Saturation
panel shows normal CPU activity. This is the baseline you will compare against during
Phase 3 chaos injection.

### Alertmanager — alert rules page, both rules in Normal state

![Grafana alert rules page showing HighErrorRate and HighCpuSaturation in Normal state](./assets/p2-alertmanager-rules-01.png)

Both alert rules appear in Grafana's alert management view. State is Normal for both —
no incident has been injected yet. Health shows `ok`, meaning Prometheus was able to
evaluate the rule expression without error.

### Alert rules expanded — expression and labels visible

![Alert rules expanded showing full PromQL expressions, labels, and health=ok](./assets/p2-alert-rules-expanded-01.png)

The expanded view confirms the PromQL expressions, severity labels, and evaluation
health for both rules. The `severity=critical` label on HighErrorRate is the label that
the Phase 4 EventBridge rule will match to decide whether to invoke the remediation.

---

## Verify it yourself

After `terraform apply` completes, use these commands to confirm the stack is healthy.
All commands run via SSM Session Manager — no SSH key or bastion needed.

### 1. Get the monitoring instance ID

```bash
cd infra/terraform/envs/prod
terraform output monitoring_instance_id
```

### 2. Confirm all four services are running

```bash
aws ssm send-command \
  --instance-ids <monitoring-instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["systemctl is-active prometheus alertmanager blackbox_exporter grafana-server"]' \
  --query "Command.CommandId" \
  --output text
```

Expected output (one line per service): `active active active active`

### 3. Confirm Prometheus sees all targets as up

```bash
aws ssm send-command \
  --instance-ids <monitoring-instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["curl -s http://localhost:9090/api/v1/targets | python3 -c \"import sys,json; [print(t['\''labels'\'']['\''job'\''], t['\''health'\'']) for t in json.load(sys.stdin)['\''data'\'']['\''activeTargets'\'']]\""]' \
  --query "Command.CommandId" \
  --output text
```

When the Phase 2 stack is healthy you should see five targets, all `up`:

```
blackbox_http  up
nginx          up
nginx          up
node_exporter  up
node_exporter  up
```

### 4. Confirm the blackbox probe is succeeding

```bash
aws ssm send-command \
  --instance-ids <monitoring-instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["curl -s \"http://localhost:9090/api/v1/query?query=probe_success\" | python3 -c \"import sys,json; d=json.load(sys.stdin); print(d['\''data'\'']['\''result'\''])\""]' \
  --query "Command.CommandId" \
  --output text
```

Expected: a result where the `value` is `1` (probe succeeded).

### 5. Confirm alert rules are loaded and healthy

```bash
aws ssm send-command \
  --instance-ids <monitoring-instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["curl -s http://localhost:9090/api/v1/rules | python3 -c \"import sys,json; [print(r['\''name'\''], r['\''health'\'']) for g in json.load(sys.stdin)['\''data'\'']['\''groups'\''] for r in g['\''rules'\'']]\""]' \
  --query "Command.CommandId" \
  --output text
```

Expected:

```
HighErrorRate    ok
HighCpuSaturation ok
```

### 6. Check the monitoring-ready log

The user_data script writes a sentinel file when the bootstrap completes cleanly:

```bash
aws ssm send-command \
  --instance-ids <monitoring-instance-id> \
  --document-name "AWS-RunShellScript" \
  --parameters 'commands=["cat /var/log/techstream-monitoring-ready.log"]' \
  --query "Command.CommandId" \
  --output text
```

Expected: `TechStream Phase 2 monitoring ready`

### 7. Open Grafana

Navigate to `http://35.153.53.108:3000` in your browser. The "TechStream - Golden
Signals" dashboard is pre-provisioned and will appear immediately after login. The
dashboard auto-refreshes every 15 seconds.

Do not commit the Grafana admin password to any file. Retrieve it from the drop-in
file on the instance via SSM Session Manager if needed.

---

## Key architectural decisions

### 1. Why self-hosted Prometheus and Grafana, not CloudWatch?

Amazon CloudWatch is the AWS-native monitoring service and would be the simplest path
to a working dashboard. We chose self-hosted Prometheus and Grafana for three reasons
that matter to this specific lab.

First, cost model. CloudWatch charges per custom metric datapoint ingested, per dashboard,
and per alarm. For a lab with four Golden Signal metrics at a 15-second scrape interval,
that is four metrics times four alarms times potentially thousands of datapoints per
hour. Prometheus stores metrics in a local TSDB for 15 days at no per-datapoint cost.
Grafana open source has no per-dashboard charge.

Second, Alertmanager's webhook routing is the mechanism the self-healing path depends
on. In Phase 4, Alertmanager fires a webhook to a local receiver when `HighErrorRate`
goes critical. That webhook is what triggers the EventBridge → Lambda remediation chain.
CloudWatch Alarms can route to SNS, but SNS → EventBridge → Lambda is a longer chain
with more moving parts and requires the alarm to have enough datapoints — CloudWatch's
evaluation period minimum is 60 seconds, which doubles the detection latency compared
to Prometheus's 15-second evaluation interval.

Third, portability. A Prometheus/Grafana stack runs identically on AWS, GCP, on-prem,
or in a local Docker Compose. The alerting expressions and dashboard JSON you write here
transfer to any environment. CloudWatch dashboards and alarm ARNs are entirely
AWS-specific.

The trade-off is operational overhead. Someone has to keep the monitoring instance
patched, the storage from filling up, and the services from crashing. For a production
deployment, a managed option (Amazon Managed Grafana, Amazon Managed Service for
Prometheus) gives you the Prometheus/Grafana ecosystem without the operational burden.
For this lab, a single `t3.small` is sufficient and the user_data fully automates the
setup.

### 2. Why the textfile collector for error counts?

nginx does not expose HTTP status code breakdowns natively. Its stub status page
(`/nginx_status`) provides only coarse connection-level counters: active connections,
accepted connections, handled connections, and requests. There is no per-status-code
count.

The options for getting status code data into Prometheus are:

- **nginx-prometheus-exporter with a custom log format** — possible but requires
  recompiling or using a paid nginx module.
- **A separate log-parsing exporter (e.g., `mtail`, `grok_exporter`)** — adds another
  process and another surface to maintain.
- **The textfile collector** — node_exporter's built-in mechanism for importing metrics
  written by an external process to files in a watched directory.

We use the textfile collector. A systemd timer fires every 15 seconds, runs a small
shell script that counts 5xx lines in the nginx access log for the last scrape window,
and writes the result to `/var/lib/node_exporter/textfile_collector/` in the Prometheus
exposition format. node_exporter picks up the file on its next scrape and exposes
`techstream_http_requests_total{status="5xx"}` alongside the system metrics it already
provides.

The trade-off is that the error count is derived from a log file rather than a live
counter. Log parsing is slightly brittle: if nginx rotates the log mid-window, the
parser may undercount. The systemd timer fires at the same 15-second interval as
Prometheus scraping, which minimises the window during which a rotation could cause a
miss. For a production system with high request rates, a proper access log exporter
would be more reliable.

### 3. Why `for: 1m` on the HighErrorRate alert?

The `for:` field in a Prometheus alert rule means: the expression must evaluate to true
continuously for this duration before the alert fires. Without `for:`, any single
evaluation where the error rate exceeds 5% would fire the alert — including momentary
spikes from a single bad request during a quiet period.

A single 15-second scrape window showing >5% errors could be:
- A momentary log parser artifact (one 5xx in a window with very few total requests).
- A legitimate but transient error (a single timeout that self-resolved).
- An actual incident.

One minute of sustained >5% errors is strong evidence of an actual incident. It is
unlikely to be noise. The cost of a false-positive in this system is non-trivial: the
Phase 4 remediation restarts services or scales the ASG. A service restart during
normal operation is disruptive.

The trade-off is one additional minute of detection latency. The total time from
incident start to remediation trigger is: `for: 1m` + Alertmanager's `group_wait: 10s`
+ Lambda invocation latency (~1–2s) + SSM Run Command execution time (~10–20s). In
practice, MTTR starts from when the alert fires, not from when the incident starts.
The 1-minute sustain window is a deliberate trade of slightly longer detection time for
much lower false-positive rate.

### 4. Why probe the ALB as the Latency target, not an app instance directly?

The Blackbox exporter can probe any HTTP endpoint. The choice of probing the ALB
(`http://<ALB_DNS>/api/health/`) rather than a specific app instance IP
(`http://10.0.10.194:80/api/health/`) reflects what we actually want to measure.

If we probe an app instance directly, we measure: TCP connection to that instance +
nginx response time on that instance. We miss: ALB routing overhead, DNS resolution
time for the ALB itself, and any issue with the ALB's own health check logic. We also
have to hard-code an instance IP, which changes every time the ASG replaces an instance.

Probing the ALB measures the complete path from the monitoring instance to the service,
as seen from a network position outside the application tier. This is the closest
approximation of end-user latency available without deploying synthetic monitoring
clients in external regions. It also automatically covers all healthy instances in the
target group — if one is slow, the ALB may route some requests to it and the latency
panel will show the degradation.

The trade-off is that the probe only fires once every 15 seconds. A latency spike that
lasts fewer than 15 seconds will not appear in this signal. For detecting sustained
latency degradation (which is what triggers meaningful alerts), 15-second resolution
is sufficient.

---

## Terraform module reference

| Path | Content |
|------|---------|
| `infra/terraform/modules/monitoring/main.tf` | EC2 instance, IAM role + profile + policies, security group, full user_data script |
| `infra/terraform/modules/monitoring/variables.tf` | `name_prefix`, `vpc_id`, `public_subnet_id`, `vpc_cidr`, `alb_dns`, `instance_type` |
| `infra/terraform/modules/monitoring/outputs.tf` | `monitoring_public_ip`, `grafana_url`, `prometheus_url`, `alertmanager_url`, `monitoring_instance_id` |
| `infra/terraform/envs/prod/main.tf` | `module "monitoring"` block wiring the module into the environment root |

---

## Step-by-step: reproducing this phase

### Prerequisites

Phase 1 must be fully applied. The monitoring module reads `module.network.vpc_id`,
`module.network.public_subnet_ids[0]`, `module.network.vpc_cidr`, and
`module.alb.alb_dns_name` — all of which are outputs from Phase 1 modules.

### Apply

```bash
cd infra/terraform/envs/prod
terraform plan -out=tfplan
terraform apply tfplan
```

The plan will show the monitoring module resources being created. No Phase 1 resources
are modified; the monitoring module is purely additive.

### Wait for bootstrap

The monitoring instance runs a 200-line user_data script that downloads and verifies
five binaries (Prometheus, Alertmanager, Blackbox exporter, node_exporter, Grafana),
writes all configuration files, and starts four systemd services. This takes 3–5
minutes on a cold `t3.small`.

You can watch progress via SSM Session Manager:

```bash
aws ssm start-session --target <monitoring-instance-id>
# on the instance:
sudo tail -f /var/log/cloud-init-output.log
```

The bootstrap is complete when you see:

```
promtool check config /etc/prometheus/prometheus.yml — SUCCESS
promtool check rules  /etc/prometheus/alert_rules.yml — SUCCESS
TechStream Phase 2 monitoring ready
```

### Outputs

```bash
terraform output grafana_url
# http://35.153.53.108:3000

terraform output prometheus_url
# http://35.153.53.108:9090

terraform output alertmanager_url
# http://35.153.53.108:9093
```

---

## Cost awareness

The monitoring instance adds to the Phase 1 billing:

| Resource | Approx. cost |
|----------|-------------|
| 1x EC2 `t3.small` (monitoring) | ~$0.0208/hr (~$15/mo) |
| 20 GB gp3 EBS (monitoring) | ~$0.0016/hr (~$1.20/mo) |
| **Phase 2 additional** | **~$0.022/hr** |
| **Phase 1 + Phase 2 total** | **~$0.127/hr** |

Prometheus stores up to 15 days of metrics in `/var/lib/prometheus` on the gp3 volume.
After 15 days the oldest data is automatically dropped. The 20 GB volume is generous
for a two-instance scrape target at 15-second resolution; you are unlikely to fill it
during a lab session.

---

## Teardown

The monitoring instance bills from the moment `terraform apply` creates it. When you
are done with Phase 2 (or any phase), run:

```bash
cd infra/terraform/envs/prod
terraform destroy
```

This destroys the entire stack: monitoring instance, app instances, ALB, NAT Gateway,
and VPC. There is no partial teardown — the modules are interdependent.

If you want to keep Phase 1 running and only destroy the monitoring instance, you can
use targeted destroy:

```bash
terraform destroy -target=module.monitoring
```

This is safe: the app instances are not affected. Phase 1 continues to run normally.
You would need to re-apply the monitoring module when you return.

---

## What Phase 3 builds on this

Phase 3 introduces the chaos script. It will inject CPU saturation and HTTP 500s into
one or both app instances. The evidence of a successful chaos run is:

- The Saturation panel on the Golden Signals dashboard spikes above 80%.
- The Errors panel climbs above 5%.
- The HighErrorRate alert transitions from Normal to Pending to Firing in the Grafana
  alert rules view and in Alertmanager.

The monitoring stack built in this phase does not need to change for Phase 3 to work.
All four panels and both alert rules are already in place and waiting.
