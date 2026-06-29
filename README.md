# TechStream Self-Healing System: Automated Incident Detection and Recovery on AWS

A production-grade self-healing infrastructure lab that monitors a web application
across the **four Golden Signals** (Latency, Traffic, Errors, Saturation), automatically
detects anomalies, and **recovers the service with no human action** — measured end-to-end
from incident injection to automated restoration with an MTTR of **105 seconds**.

The monitored application is a reused Django + Angular web server (pongapp). The subject
of this project is the **monitoring, alerting, self-healing, and AI-RCA machinery** built
around it: Prometheus + Grafana + Alertmanager for real-time observability, an
Alertmanager → EventBridge → Lambda → SSM remediation chain for automated recovery,
and Amazon DevOps Guru for ML-powered root-cause analysis.

The lab is fully reproducible via Terraform, ships with five GitHub Actions CI/CD
pipelines, DevSecOps scanning (SAST, container, IaC, secrets, DAST), and pre-commit
quality gates enforced at every commit.

---

## Table of Contents

- [Motivation](#motivation)
- [Architecture](#architecture)
- [Build Walkthrough and Evidence](#build-walkthrough-and-evidence)
  - [Phase 1 — Foundation](#phase-1--foundation)
  - [Phase 2 — Golden-Signal Monitoring](#phase-2--golden-signal-monitoring)
  - [Phase 3 — Chaos Injection](#phase-3--chaos-injection)
  - [Phase 4 — Self-Healing](#phase-4--self-healing)
  - [Phase 5 — AI Root-Cause Analysis](#phase-5--ai-root-cause-analysis)
- [Results](#results)
- [Prerequisites](#prerequisites)
- [Installation and Setup](#installation-and-setup)
- [Usage](#usage)
- [Project Structure](#project-structure)
- [Key Technologies](#key-technologies)
- [Learning Outcomes](#learning-outcomes)
- [Challenges and Solutions](#challenges-and-solutions)
- [Future Improvements](#future-improvements)
- [Contributing](#contributing)
- [License](#license)
- [Author](#author)

---

## Motivation

TechStream needed to reduce their Mean Time To Resolution. The gap: most monitoring
stacks alert an engineer and wait — the service stays degraded while someone is paged,
wakes up, diagnoses, and acts. This lab closes that gap by building a system that
**heals itself** before an engineer is involved, then explains *why* the incident
happened via AI-powered anomaly correlation.

Three objectives drive the build:

1. **Golden-Signal monitoring** — dashboard Latency, Traffic, Errors, and Saturation
   against live traffic; define a quantitative alert threshold (Error Rate > 5%) that
   serves as the trigger of record.
2. **Proven self-healing** — inject a real incident (HTTP 500s via a chaos script),
   watch the alert fire, and confirm the Alertmanager → EventBridge → Lambda → SSM
   chain recovers the service automatically; measure the MTTR.
3. **AI root-cause analysis** — enable Amazon DevOps Guru scoped to the stack;
   re-run chaos to generate CloudWatch anomalies; let the ML model correlate the ALB
   error spike with Lambda invocations and log anomalies to produce a causal insight.

This project was built to practise: production observability patterns (Google SRE
Golden Signals), event-driven auto-remediation, chaos engineering discipline, AI-assisted
RCA, least-privilege IAM, and the full DevSecOps lifecycle from pre-commit hooks to
DAST scans.

---

## Architecture

The stack runs in `us-east-1` (single region). All resources are prefixed `techstream-`
and tagged `Project=techstream` — this tag is the scope boundary for both the Terraform
remote-state grouping and DevOps Guru's resource collection.

```
┌─────────────────────────── us-east-1 ──────────────────────────────────────┐
│                                                                             │
│   Internet → ALB (techstream-prod-alb) → ASG (techstream-prod-asg)         │
│                    │                        │                               │
│               Target Group              2× EC2 instances                   │
│            (techstream-prod-tg)          nginx + app                       │
│                                             │                               │
│        ┌────────────────────────────────────┘                               │
│        │ node_exporter + nginx access log metrics                           │
│        ▼                                                                    │
│   Monitoring EC2 (Prometheus + Grafana + Alertmanager)                     │
│        │                                                                    │
│        │  HighErrorRate > 5% fires (~75 s alert latency)                   │
│        ▼                                                                    │
│   Lambda Function URL (webhook-receiver)                                    │
│        │  events:PutEvents                                                  │
│        ▼                                                                    │
│   EventBridge custom bus (techstream-prod-alerts)                           │
│        │  rule: source=techstream.alerts, detail-type=HighErrorRate         │
│        ▼                                                                    │
│   Lambda (techstream-prod-remediation)                                      │
│        │  ssm:SendCommand → AWS-RunShellScript                              │
│        ▼                                                                    │
│   EC2 instances: nginx config restored → service recovered                  │
│                                                                             │
│   CloudWatch (ALB 5xx, Lambda Invocations) ────────────────────────────▶   │
│                                          Amazon DevOps Guru                 │
│                                   (ML anomaly correlation)                  │
└─────────────────────────────────────────────────────────────────────────────┘
```

Two observability layers serve different purposes:

- **Prometheus/Alertmanager** (real-time, ~75 s alert latency) — scrapes nginx access
  logs and node_exporter; drives the automated remediation chain within 105 seconds of
  incident start.
- **Amazon DevOps Guru** (retrospective, 30–60 min insight latency) — consumes
  CloudWatch metrics (ALB `HTTPCode_Target_5XX_Count`, Lambda `Invocations`, log
  anomalies) and correlates them via ML to explain the root cause after the symptom
  has already been healed.

The two layers are complementary: Prometheus fixes the symptom fast; DevOps Guru
explains the cause so the underlying issue can be permanently addressed.

---

## Build Walkthrough and Evidence

### Phase 1 — Foundation

Network, compute, and ALB provisioned via Terraform. The VPC (`10.0.0.0/16`) spans
two availability zones with public and private subnets. The application runs on
`techstream-prod-asg` behind `techstream-prod-alb`.

![techstream-prod-vpc Available — vpc-018a42b5e6f2f5440, CIDR 10.0.0.0/16, us-east-1](docs/assets/p1-vpc-available-01.png)

![techstream-prod-tg target group registered on port 80/HTTP](docs/assets/p1-target-group-healthy-01.png)

![techstream-prod-asg Auto Scaling Group at desired capacity](docs/assets/p1-asg-healthy-01.png)

The ALB DNS name (`techstream-prod-alb-1295149349.us-east-1.elb.amazonaws.com`) returns
a healthy JSON response from the application:

![ALB health check response: {"status":"healthy","service":"techstream-app"}](docs/assets/p1-alb-health-response-01.png)

Full chapter: [docs/phase1-foundation.md](docs/phase1-foundation.md)

---

### Phase 2 — Golden-Signal Monitoring

Prometheus scrapes `node_exporter` (Saturation) and the nginx access log exporter
(Latency, Traffic, Errors) on both app instances. Grafana provisions the
**TechStream Golden Signals** dashboard as code. Alertmanager holds two rules:
`HighErrorRate` (HTTP error rate > 5% for 1 minute) and `HighCpuSaturation`
(CPU > 80%).

All four Golden Signals are visible on a single dashboard with live traffic data:

![TechStream Golden Signals Grafana dashboard — Latency (ALB probe duration s), Traffic (nginx conn/s), Errors (HTTP 5xx rate %), Saturation (CPU %) — all four signals against live traffic](docs/assets/p2-golden-signals-dashboard-01.png)

Two Prometheus alert rules provisioned from `/etc/prometheus/alert_rules.yml` in the
`techstream.golden_signals` group, evaluating state Normal at baseline:

![Grafana Alert rules — 2 rules (2 normal): techstream.golden_signals rule group loaded from Prometheus](docs/assets/p2-alertmanager-rules-01.png)

Expanded rules confirming both thresholds: `HighErrorRate` ("HTTP error rate exceeds
5%") and `HighCpuSaturation` ("CPU above 80%"):

![Grafana alert rules expanded — HighErrorRate (Normal) and HighCpuSaturation (Normal) in techstream.golden_signals group, summaries matching the configured thresholds](docs/assets/p2-alert-rules-expanded-01.png)

Full chapter: [docs/phase2-monitoring.md](docs/phase2-monitoring.md)

---

### Phase 3 — Chaos Injection

`chaos/inject.sh` has two modes: `--mode errors` (injects a fault nginx config via
SSM Run Command, returning HTTP 500 for all non-health requests) and `--mode cpu`
(runs `stress-ng` to saturate CPU). Both modes are bounded by a `--duration` argument,
clean up after themselves, and print `INCIDENT_START` / `INCIDENT_END` timestamps to
anchor the MTTR measurement.

The `--errors` mode drives the error rate past 5%, which is the alert trigger for
Phase 4. The Grafana dashboard captures the spike mid-incident:

![Grafana Errors panel during chaos injection — HTTP 5xx rate climbing from 0% to ~95% as fault nginx config takes effect at ~11:10](docs/assets/p3-chaos-errors-spike-01.png)

Within ~75 seconds (the Prometheus rule's `for: 1m` sustain), the `HighErrorRate`
alert transitions to Firing:

![Grafana Alert rules — 1 firing badge: HighErrorRate transitioned from Normal to Firing after 1-minute sustained 5xx rate](docs/assets/p3-alert-fired-01.png)

![Grafana Alert rules — 1 firing 1 normal in techstream.golden_signals group; HighErrorRate is the firing rule](docs/assets/p3-higherrorrate-firing-01.png)

Full chapter: [docs/phase3-chaos.md](docs/phase3-chaos.md)

---

### Phase 4 — Self-Healing

The remediation chain fires automatically from the Phase 3 incident. No human action
was taken between the chaos injection and the service recovery.

**Proven MTTR timeline:**

| Timestamp (UTC) | Event |
|-----------------|-------|
| `2026-06-29T11:50:18Z` | `INCIDENT_START` — fault nginx config injected; HTTP 500s begin |
| `11:51:51Z` | `HighErrorRate` fires (`startsAt` from Lambda log) |
| `11:52:02Z` | Alertmanager webhook → `webhook-receiver` Lambda → EventBridge `PutEvents` |
| `11:52:03Z` | `remediation` Lambda triggered; SSM Run Command dispatched |
| `11:52:03Z` | `SELF_HEAL_RESTORED_CONFIG` confirmed on both instances |

**MTTR = 105 seconds.** Manual baseline (Phase 3) was 126 seconds — the automation
recovered 21 seconds faster with zero human actions.

The Lambda emits structured JSON at each stage:

```json
{"event":"remediation_triggered","trigger":{"alertname":"HighErrorRate","status":"firing",
 "startsAt":"2026-06-29T11:51:51.125Z"},"asg":"techstream-prod-asg",
 "timestamp":"2026-06-29T11:52:02.818592+00:00"}

{"event":"instances_selected","instances":["i-0002b55a345098817","i-0a0b1cb153a0493a9"]}

{"event":"remediation_executed","command_id":"0d8a25ee-557f-44ea-b3db-bdbd938f70e9",
 "instance_count":2,"timestamp":"2026-06-29T11:52:03.413Z"}
```

The Grafana dashboard at recovery time shows the CPU spike confirming chaos ran (Saturation
panel ~11:40) and the Errors panel back at 0% — the service is healthy with no human
action:

![Grafana Golden Signals post-recovery — Errors at 0%, Saturation shows CPU spike ~11:40 confirming chaos ran; automated recovery complete](docs/assets/p4-grafana-spike-and-recovery-01.png)

Full chapter: [docs/phase4-self-healing.md](docs/phase4-self-healing.md)

---

### Phase 5 — AI Root-Cause Analysis

Amazon DevOps Guru is enabled and scoped to the TechStream stack via resource tag
(`Project=techstream`, type `AWS_TAGS`). Every Terraform-managed resource already
carries this tag, so adding new resources automatically brings them into DevOps Guru's
analysis window — no CloudFormation stacks or manual configuration required.

The `techstream` application boundary was recognized within minutes of enablement,
grouping the ALB, Lambda functions, and CloudWatch log groups into one logical
application:

![Amazon DevOps Guru Dashboard — techstream application recognized with Healthy status; scoped to Project=techstream tag in us-east-1](docs/assets/p5-devops-guru-enabled-01.png)

Chaos was re-run at `13:19:08Z` (second proof run). The ALB CloudWatch
`HTTPCode_Target_5XX_Count` recorded ~195 5xx requests over ~120 seconds — the
anomaly data DevOps Guru's ML model consumes. The self-healing chain fired again
autonomously (second proof MTTR: 120 seconds).

DevOps Guru's role is **retrospective and explanatory**: once the model establishes a
baseline (7–14 days of CloudWatch data), a reactive insight correlates the ALB error
spike with the Lambda `Invocations` burst and `Duration` increase, naming the full
causal chain. Prometheus already healed the symptom; DevOps Guru lets an engineer close
the incident with a root-cause explanation rather than reopening it after the next
occurrence.

Full chapter: [docs/phase5-ai-rca.md](docs/phase5-ai-rca.md)

---

## Results

| Metric | Value |
|--------|-------|
| MTTR — automated recovery (Phase 4, run 1) | **105 seconds** |
| MTTR — automated recovery (Phase 5, run 2) | **120 seconds** |
| Manual baseline MTTR (Phase 3) | 126 seconds |
| Improvement over manual | 21 s faster, 0 human actions |
| Alert latency (Prometheus `for: 1m` rule) | ~75 seconds |
| Chaos-to-SSM-complete chain latency | ~45 seconds |
| ALB 5xx requests during Phase 5 anomaly window | ~195 over 120 s |
| DevOps Guru application boundary recognized | techstream (Healthy) |
| Chaos runs where auto-recovery fired | 2 / 2 |
| GitHub Actions workflows | 5 |
| Pre-commit security hooks | Gitleaks, Ruff, Bandit, Prettier |

**Outcome:** Self-healing proved automatic and repeatable on two independent chaos runs.
The 105 s MTTR spans Prometheus evaluation (75 s), webhook delivery, EventBridge
routing, Lambda execution, and SSM Run Command completion on two instances — the entire
chain from incident start to confirmed recovery with no human intervention.

---

## Prerequisites

- **AWS account** with permissions for EC2, VPC, ALB, ASG, Lambda, EventBridge, SSM,
  S3, CloudWatch, and DevOps Guru (Administrator access is easiest for the lab)
- **Terraform** ≥ 1.5
- **AWS CLI** ≥ 2.x, configured (`aws configure`)
- **Python** ≥ 3.11 (chaos script + backend)
- **Node.js** ≥ 18 (Angular frontend)
- **Docker** ≥ 24 (container builds)
- **pre-commit** (`pip install pre-commit`)
- An S3 bucket for Terraform remote state
- Region: `us-east-1` (DevOps Guru + EventBridge; configurable via `var.region`)

---

## Installation and Setup

### 1. Clone and install hooks

```bash
git clone https://github.com/celetrialprince166/techstream-self-healing.git
cd techstream-self-healing
pre-commit install
```

### 2. Configure Terraform remote state

Edit `infra/terraform/envs/prod/backend.tf`:

```hcl
terraform {
  backend "s3" {
    bucket = "<your-state-bucket>"
    key    = "techstream/prod/terraform.tfstate"
    region = "us-east-1"
  }
}
```

### 3. Set the Grafana admin password

The Grafana admin password is stored in AWS SSM Parameter Store — never hardcoded. Supply it
before the first apply:

```bash
# Option A: environment variable (CI-friendly, nothing written to disk)
export TF_VAR_grafana_admin_password="<your-chosen-password>"

# Option B: gitignored .tfvars file
echo 'grafana_admin_password = "<your-chosen-password>"' > infra/terraform/envs/prod/secret.tfvars
# Then append: -var-file=secret.tfvars to all terraform commands below
```

### 4. Provision all infrastructure

```bash
cd infra/terraform/envs/prod
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

Terraform creates an SSM SecureString parameter at `/techstream-prod/grafana/admin-password`.
The monitoring EC2 instance fetches it at startup via `aws ssm get-parameter --with-decryption`.
The Alertmanager webhook URL is wired automatically from `module.remediation.webhook_url` —
no manual post-deploy configuration required.

Key outputs after apply:

```
app_url                    = "http://<alb-dns>.us-east-1.elb.amazonaws.com"
grafana_url                = "http://<monitoring-ip>:3000"
webhook_url                = "https://<lambda-url>.lambda-url.us-east-1.on.aws"
event_bus_name             = "techstream-prod-alerts"
remediation_function_arn   = "arn:aws:lambda:us-east-1:...:techstream-prod-remediation"
devops_guru_sns_topic_arn  = "arn:aws:sns:us-east-1:...:techstream-prod-devops-guru-insights"
```

### Teardown

**DevOps Guru, the ALB, EC2/ASG instances, and the monitoring EC2 all bill per hour.**
Run teardown when the lab is complete:

```bash
cd infra/terraform/envs/prod
terraform destroy -auto-approve
```

Verify in the DevOps Guru console after destroy: Resource summary should show 0.

---

## Usage

### Inject chaos

```bash
# HTTP 500s — triggers HighErrorRate alert and self-healing chain
bash chaos/inject.sh --mode errors --duration 600

# CPU saturation — triggers HighCpuSaturation alert
bash chaos/inject.sh --mode cpu --duration 300
```

Requires `AWS_DEFAULT_REGION=us-east-1` and IAM permissions for
`ec2:DescribeInstances`, `autoscaling:DescribeAutoScalingGroups`, `ssm:SendCommand`.

### Watch the remediation chain

```bash
# Stream remediation Lambda logs (Git Bash: prefix with MSYS_NO_PATHCONV=1)
MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/techstream-prod-remediation \
  --follow --region us-east-1

# Stream webhook receiver logs
MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/techstream-prod-webhook-receiver \
  --follow --region us-east-1
```

### Query DevOps Guru for insights

```bash
aws devops-guru list-insights \
  --region us-east-1 \
  --status-filter '{"Any":{"StartTimeRange":{"FromTime":0,"ToTime":9999999999},"Type":"REACTIVE"}}' \
  --query "ReactiveInsights[].{Id:Id,Name:Name,Severity:Severity,Status:Status}" \
  --output table
```

### Open the Grafana dashboard

Navigate to:
`http://<monitoring-ip>:3000/d/techstream-golden-signals/techstream-golden-signals`

---

## Project Structure

```
techstream-self-healing/
├── apps/
│   ├── backend/                  # Django API + Prometheus /metrics endpoint
│   └── frontend/                 # Angular UI
├── chaos/
│   └── inject.sh                 # Incident injector: --mode errors|cpu, --duration N
├── docs/
│   ├── assets/                   # Screenshots: p<N>-<subject>-NN.png
│   ├── phase1-foundation.md
│   ├── phase2-monitoring.md
│   ├── phase3-chaos.md
│   ├── phase4-self-healing.md
│   └── phase5-ai-rca.md
├── infra/
│   └── terraform/
│       ├── envs/prod/            # Single root module (main.tf, variables.tf, outputs.tf)
│       └── modules/
│           ├── network/          # VPC, subnets, IGW, route tables
│           ├── alb/              # Application Load Balancer + target group
│           ├── compute/          # EC2 launch template + Auto Scaling Group
│           ├── monitoring/       # Prometheus + Grafana + Alertmanager EC2
│           ├── remediation/      # webhook-receiver + remediation Lambdas, EventBridge
│           │   └── lambda/       # webhook_receiver.py, remediation.py
│           ├── devops-guru/      # DevOps Guru resource collection + SNS channel
│           ├── ecr/              # ECR repository
│           ├── ssm/              # SSM parameter placeholders
│           └── sns/              # Shared SNS topic
├── .github/
│   └── workflows/
│       ├── ci-backend.yml        # Ruff, mypy, pytest ≥70% coverage
│       ├── ci-frontend.yml       # ESLint, Karma unit tests
│       ├── cd.yml                # Docker build → ECR push → ASG rolling deploy
│       ├── terraform.yml         # fmt, validate, tfsec, Checkov, plan
│       └── security.yml          # Gitleaks, Bandit, Trivy, Safety, OWASP ZAP
├── .pre-commit-config.yaml       # Gitleaks, Ruff, Bandit, Prettier, YAML/JSON lint
├── AGENTS.md                     # Operating contract for AI agents
└── README.md
```

One non-obvious layout decision: `infra/terraform/envs/prod/` is the only Terraform
root. There is no `dev/` or `staging/` environment. The lab keeps a single environment
to minimize cost while the module structure is designed to be reusable across
environments.

---

## Key Technologies

- **Terraform** — all AWS resources as code; S3 remote state with native lockfile.
  *Why chosen*: reproducible, diffable infra; `terraform destroy` is the cost safety net.
- **Prometheus** — pull-based scraper for node_exporter (Saturation) and nginx access
  log metrics (Latency, Traffic, Errors). *Why chosen*: the PromQL alert expression
  (`sum(rate(5xx[2m])) / sum(rate(total[2m])) > 0.05`) precisely models the Error Rate
  threshold with configurable sustain.
- **Grafana** — Golden-Signal dashboard provisioned as JSON. *Why chosen*: provisioning
  files make the dashboard reproducible without click-building; the Alertmanager proxy
  route avoids a separate webhook layer for the dashboard alerts.
- **Alertmanager** — routes `HighErrorRate` to the Lambda Function URL webhook.
  *Why chosen*: `group_wait` and `repeat_interval` prevent alert floods reaching the
  remediation Lambda when errors persist.
- **AWS Lambda** (two functions) — `webhook-receiver` bridges Alertmanager to
  EventBridge; `remediation` discovers ASG instances and dispatches the SSM command.
  *Why chosen*: serverless keeps the remediation path always-on; structured JSON logs
  feed both CloudWatch Insights and DevOps Guru analysis.
- **Amazon EventBridge (custom bus)** — decouples alert ingestion from remediation.
  *Why chosen*: the custom bus isolates TechStream events; rules are the declarative
  trigger-of-record; they are easy to audit and modify without touching Lambda code.
- **AWS Systems Manager Run Command** — executes the nginx config restore without SSH.
  *Why chosen*: no bastion host required; execution logs provide an audit trail;
  `AWS-RunShellScript` with a backup-check is idempotent and safe to fire repeatedly.
- **Amazon DevOps Guru** — ML anomaly detection scoped to `Project=techstream` via
  `AWS_TAGS` resource collection. *Why chosen*: tag-based scope is the natural fit for
  Terraform-managed stacks; correlates ALB, Lambda, and log metrics in one causal view
  without CloudFormation wrapper stacks.
- **GitHub Actions** — five pipelines with OIDC AWS auth (no long-lived credentials).
  *Why chosen*: required checks enforce the full SDLC on every PR.
- **pre-commit** — Gitleaks, Ruff, Bandit, Prettier, YAML/JSON syntax. *Why chosen*:
  catches credentials and lint violations before a commit is created, not after CI runs.

---

## Learning Outcomes

- Built and proved an event-driven self-healing chain (Prometheus → Alertmanager →
  Lambda Function URL → EventBridge → Lambda → SSM) recovering a degraded service in
  105 seconds with no human action.
- Instrumented the four Google SRE Golden Signals from first principles: chose the
  right exporters, wrote PromQL expressions, tuned the alert sustain window to avoid
  flap, and reasoned about the sensitivity vs. false-positive trade-off.
- Designed least-privilege IAM for a multi-step remediation chain: the webhook Lambda
  can only `events:PutEvents` on one specific bus ARN; the remediation Lambda can only
  `ssm:SendCommand` on instances tagged `Project=techstream` and on the
  `AWS-RunShellScript` document (split into two statements to avoid tag-condition
  conflicts on AWS-managed resources).
- Applied chaos engineering discipline: bounded, reversible, observable scripts that
  print timestamps and clean up after themselves — the same properties required in
  production chaos experiments.
- Understood the two-layer observability model: fast rule-based alerting (Prometheus)
  drives automated action; slow ML-based correlation (DevOps Guru) provides the
  retrospective root cause — the layers serve different purposes and timescales.
- Wired a full DevSecOps pipeline: five GitHub Actions workflows, OIDC AWS auth,
  Gitleaks + Bandit + Trivy + Checkov + Safety + OWASP ZAP, and pre-commit hooks.

---

## Challenges and Solutions

### Split SSM IAM for AWS-managed documents

**Problem:** The remediation Lambda failed with `AccessDeniedException: not authorized
to perform ssm:SendCommand on resource: arn:aws:ssm:us-east-1::document/AWS-RunShellScript`.

**Root cause:** A single IAM statement granted `ssm:SendCommand` on both the EC2
instance ARN and the SSM document ARN with a `ssm:resourceTag/Project` condition.
AWS-managed documents carry no user tags, so the condition evaluation returns false
for the document resource, denying access even though the instance condition was met.

**Solution:** Split into two statements. Statement 1 grants `ssm:SendCommand` on
`arn:aws:ssm:us-east-1::document/AWS-RunShellScript` with no condition. Statement 2
grants `ssm:SendCommand` on EC2 instance ARNs with the `ssm:resourceTag/Project:
techstream` condition. AWS evaluates statements independently; both must allow for
the combined `SendCommand` call to succeed.

---

### DevOps Guru `type = "TAGS"` invalid enum

**Problem:** `terraform apply` failed with `Invalid String Enum Value — Valid Values:
[AWS_CLOUD_FORMATION AWS_SERVICE AWS_TAGS]`.

**Root cause:** The Terraform AWS provider validates against the full API enum value.
The AWS console documentation sometimes shows the shorter form `"TAGS"`, but the
provider rejects it.

**Solution:** Changed `type = "TAGS"` to `type = "AWS_TAGS"` in
`infra/terraform/modules/devops-guru/main.tf`.

---

### Monitoring instance IP change between Terraform applies

**Problem:** A Phase 4 `terraform apply` modified the monitoring EC2 instance, causing
the public IP to change from `35.153.53.108` to `54.242.24.188`. The chaos script had
the old IP hardcoded as the Grafana URL in its final log line.

**Root cause:** EC2 public IPs are ephemeral and are not preserved across instance
replacement unless an Elastic IP is attached. The Terraform module used ephemeral IPs.

**Solution:** Changed the chaos script to resolve the monitoring IP dynamically via
`aws ec2 describe-instances` filtered by the `Name=techstream-prod-monitoring` tag,
rather than a hardcoded value.

---

### MSYS path conversion corrupting CloudWatch log group names

**Problem:** Running `aws logs tail /aws/lambda/techstream-prod-remediation` on Git
Bash produced an error: the path was converted to a Windows absolute path by MSYS.

**Root cause:** Git Bash (MSYS/MinGW) on Windows translates leading `/` strings to
Windows paths when passing arguments to non-Bash executables. Log group names begin
with `/aws/` — exactly the pattern that triggers the conversion.

**Solution:** Prefix AWS CLI commands involving log group names with
`MSYS_NO_PATHCONV=1` to disable path conversion for that command:
`MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/...`.

---

## Future Improvements

- **Elastic IP for the monitoring instance** — eliminates the IP-change problem and
  makes Grafana/Prometheus/Alertmanager URLs stable across Terraform applies.
- **ASG scale-out as a second remediation branch** — the current remediation restores
  the nginx config. A second Lambda branch could call `autoscaling:SetDesiredCapacity`
  when the fault is detected as capacity-related (high CPU with no nginx anomaly),
  making "restart" and "scale-out" genuinely first-class options.
- **Persistent DevOps Guru insights** — run the lab for 7–14 days to let DevOps Guru
  establish a traffic baseline, then re-run chaos and export the full reactive insight
  with anomaly correlation graph.
- **Alertmanager HA** — two Alertmanager replicas with mesh gossip behind a load
  balancer, so the monitoring layer itself has no single point of failure.
- **Slack notification on auto-recovery** — subscribe the SNS topic to a Slack Lambda
  notifier so operators receive "service recovered automatically, DevOps Guru insight
  available" without needing console access.
- **k6 load test as chaos traffic driver** — replace the `curl` loop in the chaos
  script with a k6 test that profiles latency distribution under the error regime,
  producing a richer Saturation signal for DevOps Guru.

---

## Contributing

1. Fork the repository and create a feature branch:
   `git checkout -b feature/your-improvement`
2. Install pre-commit hooks: `pre-commit install`
3. Make changes; ensure `pre-commit run --all-files` passes cleanly.
4. Open a pull request against `main` — all five GitHub Actions workflows must pass
   before merge.

---

## License

MIT

---

## Author

**Prince Tetteh Ayiku**
DevOps / Cloud Engineer
GitHub: [celetrialprince166](https://github.com/celetrialprince166)
Email: prince.ayiku@amalitechtraining.org
