# Phase 1 — Foundation: Network, EC2/ASG, and the Application Load Balancer

**Date completed:** 2026-06-29  
**Terraform resources applied:** 34  
**Region:** `us-east-1`

---

## Overview

Phase 1 lays the structural foundation that every later phase depends on. By the end of
this phase you have:

- A production-style VPC with public and private subnets across two availability zones.
- An internet-facing Application Load Balancer (ALB) routing traffic to healthy app
  instances.
- An Auto Scaling Group (ASG) running two EC2 instances behind that ALB, already
  answering health-check requests.
- Remote Terraform state stored in S3 with native lock files.
- Every instance pre-loaded with `node_exporter` so Phase 2 Prometheus scraping
  requires no re-launch.

The application itself — an nginx stub serving JSON from `/api/health/` and `/` —
is intentionally minimal. The point of this lab is the monitoring, self-healing, and
AI-RCA machinery that surrounds it. A real Django/Angular application is carried in
`apps/` and will be wired in during a later phase; for now the stub lets us confirm
the load-balancing and health-check pipelines work before adding complexity.

---

## Architecture

```
Internet
   │
   ▼
ALB (techstream-prod-alb)                        Public subnets
   │   10.0.0.0/24  us-east-1a
   │   10.0.1.0/24  us-east-1b
   │
   │  (HTTP :80 → target group)
   │
   ├──► EC2 instance (us-east-1a)                Private app subnets
   └──► EC2 instance (us-east-1b)                10.0.10.0/24  us-east-1a
                                                  10.0.11.0/24  us-east-1b
        │   (outbound via NAT)
        ▼
    NAT Gateway (us-east-1a public subnet)
        │
        ▼
    Internet Gateway → Internet
```

**Module breakdown:**

| Module | Resources | Purpose |
|--------|-----------|---------|
| `modules/network` | VPC, 2× public subnet, 2× private subnet, IGW, NAT GW, EIP, 2× route table + associations | Network plumbing |
| `modules/alb` | ALB SG, ALB, target group, HTTP listener | Internet-facing edge |
| `modules/compute` | IAM role + profile, app SG, launch template, ASG | Application compute |

The root module at `infra/terraform/envs/prod/main.tf` wires the three modules together
and stubs out the Phase 2–5 modules as commented-out blocks — they are uncommented as
each phase is built.

---

## Step-by-Step: What Was Built

### 1. Bootstrap remote state

Before running `terraform init`, the S3 bucket for remote state must exist. Create it
once with the AWS CLI:

```bash
aws s3api create-bucket \
  --bucket techstream-tfstate-<account-id>-use1 \
  --region us-east-1

aws s3api put-bucket-versioning \
  --bucket techstream-tfstate-<account-id>-use1 \
  --versioning-configuration Status=Enabled

aws s3api put-bucket-encryption \
  --bucket techstream-tfstate-<account-id>-use1 \
  --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
```

The `backend.tf` in `envs/prod/` then points at this bucket:

```hcl
terraform {
  backend "s3" {
    bucket       = "techstream-tfstate-648637468459-use1"
    key          = "techstream/prod/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true   # native S3 lock — no DynamoDB table needed
  }
}
```

The `use_lockfile = true` flag uses the S3 conditional write feature introduced in
Terraform 1.10+. It writes a `.tflock` object next to the state file using an `If-None-Match`
conditional PUT, which gives you state locking without the cost and operational overhead
of a DynamoDB table.

### 2. Initialize and plan

```bash
cd infra/terraform/envs/prod
terraform init
terraform plan -out=tfplan
```

The plan should show 34 resources to create (0 to change, 0 to destroy).

### 3. Apply

```bash
terraform apply tfplan
```

Terraform creates the resources in dependency order: VPC → subnets + IGW → NAT GW →
route tables → ALB + target group → launch template → ASG. The ASG registers the two
instances with the target group automatically via `target_group_arns`.

### 4. Verify

After apply, confirm the outputs:

```bash
terraform output alb_dns_name
# → techstream-prod-alb-1295149349.us-east-1.elb.amazonaws.com
```

Run the smoke tests:

```bash
curl http://techstream-prod-alb-1295149349.us-east-1.elb.amazonaws.com/api/health/
```

Expected response:

```json
{"status":"healthy","service":"techstream-app"}
```

```bash
curl http://techstream-prod-alb-1295149349.us-east-1.elb.amazonaws.com/
```

Expected response:

```json
{"status":"running","phase":1}
```

---

## Verification Evidence

The following screenshots were captured at the time of apply (2026-06-29) and are
stored in `docs/assets/`.

### VPC — Available

![VPC techstream-prod-vpc in Available state, CIDR 10.0.0.0/16](assets/p1-vpc-available-01.png)

`vpc-018a42b5e6f2f5440`, state `Available`, DNS resolution and DNS hostnames both
enabled.

### ASG — 2/2 Healthy, At Desired Capacity

![ASG techstream-prod-asg showing 2/2 Healthy and At desired capacity](assets/p1-asg-healthy-01.png)

Desired=2, Min=1, Max=4. Both instances are `Healthy` from the ASG's perspective, which
at this point means the ELB health check is passing on both.

### Target Group — 2/2 Healthy

![Target group techstream-prod-tg showing 2 healthy, 0 unhealthy targets](assets/p1-target-group-healthy-01.png)

The ALB is hitting `/api/health/`, receiving `HTTP 200`, and marking both registered
instances as healthy. This is the ground truth for Phase 4 — the self-healing path
depends on targets going unhealthy here first.

### ALB Health Endpoint — Live Response

![Browser showing JSON response from ALB health endpoint](assets/p1-alb-health-response-01.png)

The browser confirms end-to-end connectivity: Internet → ALB → private EC2 → nginx →
JSON response. The ALB DNS is fully resolvable and the round-trip is functioning.

---

## Key Design Decisions

Each decision below reflects a deliberate trade-off. Understanding the trade-off is as
important as knowing the choice itself.

### 1. Public subnets for the ALB; private subnets for EC2

**What:** The ALB lives in the two public subnets (`10.0.0.0/24`, `10.0.1.0/24`).
The application EC2 instances live in the two private subnets (`10.0.10.0/24`,
`10.0.11.0/24`) with `map_public_ip_on_launch = false`.

**Why:** Defense in depth. The ALB is the only entry point from the internet and is
designed to accept public traffic. The EC2 instances hold the application code and
potentially sensitive data — they should never be directly reachable from the internet.
An attacker who finds a vulnerability in the application cannot reach the instance
directly; they would have to compromise the ALB first, and the ALB does not expose a
shell.

**Trade-off:** The private instances need a path out to the internet for package
updates, SSM endpoint calls, and ECR pulls. That path is the NAT Gateway. Adding NAT
costs roughly $0.045/hr on top of data-transfer charges.

### 2. Single NAT Gateway

**What:** One NAT Gateway placed in `us-east-1a`. Both private subnets share the same
private route table pointing at it.

**Why:** This is an accepted lab cost trade-off. A production HA deployment would place
one NAT Gateway per availability zone and maintain two separate private route tables,
one per AZ. If `us-east-1a` loses connectivity, the `us-east-1b` instances in a
single-NAT setup lose outbound internet access even though they are otherwise healthy.

**Cost saving:** Single NAT at ~$0.045/hr vs. two NATs at ~$0.090/hr. Over a 30-day
month the saving is roughly $32. For a lab that is torn down after testing, this is
acceptable. The lab explicitly surfaces this trade-off so readers know not to copy the
pattern into production.

**To make it HA:** Create a second EIP, a second NAT Gateway in the `us-east-1b` public
subnet, a second private route table, and associate the `us-east-1b` app subnet to that
second table.

### 3. ELB health check type on the ASG, not EC2

**What:** The ASG uses `health_check_type = "ELB"` rather than the default `"EC2"`.

**Why:** The `"EC2"` check only detects whether the underlying hypervisor can reach the
instance (i.e., it is running and not unresponsive at the hardware level). It does not
detect that nginx crashed, that the application is returning errors, or that the
instance is overloaded. The `"ELB"` check means the ASG replaces an instance when
the ALB itself reports it unhealthy — a failed HTTP health check, too many 5xx
responses, or a connection timeout.

**Why this matters for Phase 4:** The Phase 4 self-healing path is triggered by the
ALB target group marking instances unhealthy. If the ASG only used EC2 checks, it
would never see the application-level failure and would not attempt a replacement.
With `health_check_type = "ELB"`, unhealthy targets in the ALB automatically trigger
ASG instance replacement — this is the core of the self-healing loop.

**Trade-off:** The 120-second `health_check_grace_period` means newly launched instances
are not checked for the first two minutes. This prevents a false-unhealthy verdict
during the bootstrap window when nginx is still starting. If the grace period is too
short, new instances are terminated before they are ready. If it is too long, a
genuinely broken instance survives longer than it should.

### 4. IMDSv2 required on every instance

**What:** The launch template sets `http_tokens = "required"`, which forces all
requests to the EC2 Instance Metadata Service to use the session-oriented IMDSv2
protocol.

**Why:** IMDSv1 allows any process on the instance — or any SSRF vulnerability in the
application — to make an unauthenticated HTTP GET to `http://169.254.169.254/` and
retrieve IAM credentials, the instance identity document, and other sensitive metadata.
This class of attack was the root cause of the 2019 Capital One breach. IMDSv2
requires a preliminary PUT request to obtain a session token, which SSRF vulnerabilities
(which can only make GET requests) cannot perform.

**Trade-off:** Some older SDKs and agent software that predate IMDSv2 will fail to
retrieve instance metadata. In this lab, all software (SSM agent, CloudWatch agent,
node_exporter) is either native or configured to use IMDSv2. For a heterogeneous fleet
with legacy software, you would audit each component before enforcing `required`.

### 5. No SSH key pairs — SSM Session Manager only

**What:** The launch template has no `key_name`. There is no bastion host. The only
shell access path is AWS Systems Manager Session Manager over HTTPS.

**Why:** SSH key pairs introduce several risks: keys can be copied, forgotten in
`~/.ssh/known_hosts`, committed to source control by mistake, or left on developer
laptops after the engineer leaves. Every active key pair is an attack surface. SSM
Session Manager eliminates all of that: access is governed by IAM policies, every
session is logged to CloudWatch Logs and S3, and there is no TCP port 22 to scan or
exploit.

**Why this matters for Phase 4:** The Phase 4 remediation uses SSM Run Command to
restart the application service on a target instance. Because the instance already has
`AmazonSSMManagedInstanceCore` attached to its IAM profile, the SSM Run Command path
works without any additional network access or credential distribution. If we had used
SSH keys, the Lambda remediation function would need to store and use a private key —
a secret-management problem we have entirely avoided.

**Trade-off:** Debugging is slightly more cumbersome during development — you must use
the AWS console or `aws ssm start-session` rather than a plain `ssh` command.
The operational security gain is worth it.

### 6. node_exporter pre-installed in user_data

**What:** The launch template user_data installs Prometheus `node_exporter` v1.8.1
as a systemd service listening on port 9100 during first boot.

**Why:** Phase 2 needs Prometheus to scrape CPU, memory, disk, and network metrics
from every EC2 instance. If node_exporter were not pre-installed, Phase 2 would
require either an SSM Run Command to install it on all running instances, or a new
launch template version triggering an instance refresh (which takes 5–10 minutes per
batch). Installing it at launch means Phase 2 can configure scraping targets and
immediately see metrics from the existing instances.

**Trade-off:** Every instance now runs a metrics exporter permanently, consuming a
small amount of CPU and memory. For a `t3.small` the overhead is negligible. The app
security group already allows port 9100 ingress from within the VPC CIDR so the Phase 2
Prometheus server can reach it.

### 7. Least-privilege IAM — three managed policies, no wildcards

**What:** The EC2 instance profile attaches exactly three AWS-managed policies:
- `AmazonSSMManagedInstanceCore` — enables SSM Session Manager and Run Command.
- `AmazonEC2ContainerRegistryReadOnly` — allows ECR image pulls.
- `CloudWatchAgentServerPolicy` — allows the CloudWatch agent to publish metrics and logs.

No `Action: "*"` appears anywhere in the IAM configuration.

**Why:** The principle of least privilege means an instance that is compromised can only
do what it needs to do — it cannot enumerate all S3 buckets, modify security groups,
or create IAM users. The three policies map directly to three concrete needs: shell
access via SSM (Phase 4 remediation), container image delivery (future CD pipeline),
and metrics publication (Phase 2 observability).

**Trade-off:** When a new capability is needed (for example, publishing to an SNS topic
for alerting), an explicit policy addition is required. This is intentional friction —
it forces a conscious decision about what new access is granted.

### 8. Rolling instance refresh on the ASG

**What:** The ASG `instance_refresh` block uses the `"Rolling"` strategy with
`min_healthy_percentage = 50`.

**Why:** When the launch template changes — for example, after updating the application
or changing the user_data — the ASG will replace instances in batches, keeping at least
50% healthy at all times. This gives zero-downtime updates without requiring a blue/green
deployment setup.

**Trade-off:** With `min_healthy_percentage = 50` and `desired_capacity = 2`, the ASG
will replace one instance at a time, effectively halving capacity during the refresh
window. For a lab with two instances this is acceptable. A production deployment with
higher traffic would set a higher minimum (e.g., 90%) or increase the desired count
to absorb the temporary reduction.

---

## Terraform Module Reference

All modules are in `infra/terraform/modules/`. The environment root is
`infra/terraform/envs/prod/`. No module-level variables contain secrets — all
sensitive values use SSM Parameter Store (Phase 3+).

| Path | Content |
|------|---------|
| `modules/network/main.tf` | VPC, subnets, IGW, NAT GW, EIP, route tables |
| `modules/alb/main.tf` | ALB, security group, target group, HTTP listener |
| `modules/compute/main.tf` | IAM role/profile, app security group, launch template, ASG |
| `envs/prod/main.tf` | Root module: wires the three modules; stubs Phases 2–5 |
| `envs/prod/backend.tf` | S3 remote state configuration |
| `envs/prod/variables.tf` | All input variables with defaults |

---

## Cost Awareness

The following resources bill continuously from the moment `terraform apply` completes:

| Resource | Approx. cost |
|----------|-------------|
| 2× EC2 `t3.small` | ~$0.052/hr (~$37/mo) |
| Application Load Balancer | ~$0.008/hr + LCU charges (~$6/mo base) |
| NAT Gateway | ~$0.045/hr + data-transfer charges (~$32/mo) |
| **Total Phase 1** | **~$0.105/hr** |

These are on-demand prices in `us-east-1` as of mid-2025. Actual charges depend on
traffic volume and data transfer.

Note: Phase 2 adds a monitoring EC2 instance; Phase 5 adds Amazon DevOps Guru, which
bills per resource analyzed. Both are flagged at their respective phases.

---

## Teardown

When you are done with the lab or any phase, destroy all resources to stop billing:

```bash
cd infra/terraform/envs/prod
terraform destroy
```

Terraform will show a plan of 34 resources to destroy. Confirm with `yes`.

After destroy, the S3 state bucket itself is not removed by Terraform (it was
bootstrapped manually). If you want to clean that up too:

```bash
# Empty the bucket first (versioned objects must be deleted explicitly)
aws s3 rm s3://techstream-tfstate-648637468459-use1 --recursive

aws s3api delete-bucket \
  --bucket techstream-tfstate-648637468459-use1 \
  --region us-east-1
```

**Important:** If you reach Phase 5 and enable Amazon DevOps Guru, it must be
explicitly disabled in the AWS console or via the CLI before running `terraform
destroy` — otherwise it continues to bill against the resource ARNs even after the
resources are gone.

---

## What Phase 2 Will Build On Top of This

Phase 2 stands up a Prometheus + Grafana + Alertmanager monitoring stack. It will:

1. Launch a new EC2 instance in the public subnet (or a separate monitoring subnet)
   running Prometheus and Grafana.
2. Configure Prometheus to scrape `node_exporter` on port 9100 from both app
   instances — the security group rule for this is already in place.
3. Build the Golden-Signal Grafana dashboard: Latency (ALB `TargetResponseTime`),
   Traffic (ALB `RequestCount`), Errors (ALB `HTTPCode_Target_5XX_Count`), Saturation
   (node_exporter CPU and memory).
4. Define the `Error Rate > 5%` Alertmanager rule that Phase 4's self-healing path
   listens for.

Everything Phase 2 needs from the network layer — the VPC, the subnets, the security
group rules for port 9100 — is already provisioned and waiting.
