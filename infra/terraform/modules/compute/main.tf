# ---------------------------------------------------------------------------
# TechStream compute module — EC2 launch template + Auto Scaling Group.
#
# Architecture rationale:
#   - No key pairs: SSM Session Manager is the sole access path. This satisfies
#     least-privilege (no SSH port open), simplifies IAM, and supports the Phase 4
#     SSM Run Command remediation path without any additional setup.
#   - IMDSv2 required (http_tokens=required) to prevent SSRF-via-metadata attacks.
#   - The app security group only allows port 80 ingress from the ALB SG — never
#     from 0.0.0.0/0. Port 9100 (node_exporter) is allowed from within the VPC
#     CIDR so the Phase 2 Prometheus server can scrape metrics.
#   - IAM instance profile grants three managed policies:
#       AmazonSSMManagedInstanceCore  — SSM Session Manager + Run Command (Phase 4)
#       AmazonEC2ContainerRegistryReadOnly — ECR pull for Phase 2+ app image
#       CloudWatchAgentServerPolicy   — CW agent metrics (Phase 2 + DevOps Guru)
#   - desired=2, max=4: enough capacity for the chaos test to scale out (Phase 4)
#     while keeping Phase 1 costs low.
#   - ELB health checks: the ASG deregisters unhealthy instances from the ALB
#     *and* replaces them — so the ALB health check drives the self-healing
#     scaling behaviour used in Phase 4.
# ---------------------------------------------------------------------------

# ---- Latest Amazon Linux 2023 AMI ----
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ---- IAM role for the EC2 instances ----
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = "${var.name_prefix}-app-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = { Name = "${var.name_prefix}-app-role" }
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "ecr_readonly" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy_attachment" "cw_agent" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_instance_profile" "app" {
  name = "${var.name_prefix}-app-profile"
  role = aws_iam_role.app.name
  tags = { Name = "${var.name_prefix}-app-profile" }
}

# ---- App instance security group ----
resource "aws_security_group" "app" {
  name        = "${var.name_prefix}-app-sg"
  description = "App instances: HTTP from ALB only; node_exporter from VPC; SSM via HTTPS outbound"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name_prefix}-app-sg" }
}

# HTTP from ALB SG only — never from 0.0.0.0/0
resource "aws_vpc_security_group_ingress_rule" "app_http_from_alb" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = var.alb_sg_id
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
  description                  = "HTTP from ALB security group only"
}

# node_exporter (9100) from within the VPC — Prometheus scrape (Phase 2)
resource "aws_vpc_security_group_ingress_rule" "app_node_exporter" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = var.vpc_cidr
  from_port         = 9100
  to_port           = 9100
  ip_protocol       = "tcp"
  description       = "node_exporter scrape from Prometheus (Phase 2)"
}

# nginx-prometheus-exporter (9113) from within the VPC — Prometheus nginx scrape (Phase 2)
resource "aws_vpc_security_group_ingress_rule" "app_nginx_exporter" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = var.vpc_cidr
  from_port         = 9113
  to_port           = 9113
  ip_protocol       = "tcp"
  description       = "nginx-prometheus-exporter scrape from Prometheus (Phase 2)"
}

# All outbound: needed for SSM endpoint, ECR pulls, package updates, NAT
resource "aws_vpc_security_group_egress_rule" "app_all_out" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Allow all outbound (NAT to SSM/ECR/OS updates)"
}

# ---- Launch template ----
locals {
  user_data = <<-USERDATA
#!/bin/bash
set -euxo pipefail
dnf update -y
dnf install -y nginx cronie

# ---------------------------------------------------------------------------
# nginx — serve health endpoint + stub_status (for nginx-prometheus-exporter)
# ---------------------------------------------------------------------------
rm -f /etc/nginx/conf.d/default.conf
cat > /etc/nginx/conf.d/techstream.conf << 'NGINX'
server {
    listen 80 default_server;
    server_name _;

    # Access log — used by the textfile-collector cron to count status classes
    access_log /var/log/nginx/access.log combined;

    location /api/health/ {
        default_type application/json;
        return 200 '{"status":"healthy","service":"techstream-app"}';
    }
    location / {
        default_type application/json;
        return 200 '{"status":"running","phase":2}';
    }
}

# stub_status — localhost only (nginx-prometheus-exporter scrapes this)
server {
    listen 127.0.0.1:8080;
    server_name localhost;
    location /nginx_status {
        stub_status on;
        allow 127.0.0.1;
        deny all;
    }
}
NGINX
systemctl enable nginx
systemctl start nginx

# ---------------------------------------------------------------------------
# node_exporter 1.8.1 — saturation (CPU, memory, disk) + textfile collector
# ---------------------------------------------------------------------------
useradd --no-create-home --shell /bin/false node_exporter 2>/dev/null || true
NODE_EXPORTER_VERSION="1.8.1"
NODE_EXPORTER_SHA256="fbadb376afa7c883f87f70795700a8a200f7fd45412532cc1938a24d41078011"
cd /tmp
curl -LO "https://github.com/prometheus/node_exporter/releases/download/v$${NODE_EXPORTER_VERSION}/node_exporter-$${NODE_EXPORTER_VERSION}.linux-amd64.tar.gz"
echo "$${NODE_EXPORTER_SHA256}  node_exporter-$${NODE_EXPORTER_VERSION}.linux-amd64.tar.gz" | sha256sum -c -
tar xvfz "node_exporter-$${NODE_EXPORTER_VERSION}.linux-amd64.tar.gz"
cp "node_exporter-$${NODE_EXPORTER_VERSION}.linux-amd64/node_exporter" /usr/local/bin/
rm -rf "node_exporter-$${NODE_EXPORTER_VERSION}.linux-amd64"

# Textfile-collector directory (owned by node_exporter user)
mkdir -p /var/lib/node_exporter/textfile_collector
chown -R node_exporter:node_exporter /var/lib/node_exporter

cat > /etc/systemd/system/node_exporter.service << 'SYSD'
[Unit]
Description=Node Exporter
After=network.target

[Service]
User=node_exporter
ExecStart=/usr/local/bin/node_exporter \
  --collector.textfile.directory=/var/lib/node_exporter/textfile_collector
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
SYSD
systemctl daemon-reload
systemctl enable node_exporter
systemctl start node_exporter

# ---------------------------------------------------------------------------
# nginx-prometheus-exporter 1.3.0 — traffic metrics (port 9113)
# Points at the stub_status endpoint on localhost:8080
# ---------------------------------------------------------------------------
useradd --no-create-home --shell /bin/false nginx_exporter 2>/dev/null || true
NGINX_EXP_VERSION="1.3.0"
NGINX_EXP_SHA256="4e27d332281e6bda7514f51f5a6e7c62f8bfb7667d459095a4c73d437b2d27ad"
cd /tmp
curl -LO "https://github.com/nginxinc/nginx-prometheus-exporter/releases/download/v$${NGINX_EXP_VERSION}/nginx-prometheus-exporter_$${NGINX_EXP_VERSION}_linux_amd64.tar.gz"
echo "$${NGINX_EXP_SHA256}  nginx-prometheus-exporter_$${NGINX_EXP_VERSION}_linux_amd64.tar.gz" | sha256sum -c -
tar xvfz "nginx-prometheus-exporter_$${NGINX_EXP_VERSION}_linux_amd64.tar.gz"
cp nginx-prometheus-exporter /usr/local/bin/
rm -f nginx-prometheus-exporter

cat > /etc/systemd/system/nginx_prometheus_exporter.service << 'SYSD'
[Unit]
Description=NGINX Prometheus Exporter
After=nginx.service
Requires=nginx.service

[Service]
User=nginx_exporter
ExecStart=/usr/local/bin/nginx-prometheus-exporter \
  -nginx.scrape-uri=http://127.0.0.1:8080/nginx_status \
  -web.listen-address=:9113
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
SYSD
systemctl daemon-reload
systemctl enable nginx_prometheus_exporter
systemctl start nginx_prometheus_exporter

# ---------------------------------------------------------------------------
# Textfile-collector cron: nginx HTTP status class counters
# Runs every 15 s via a systemd timer — feeds techstream_http_requests_total
# which is the metric the HighErrorRate alert fires on (Phase 4 trigger).
# ---------------------------------------------------------------------------
cat > /usr/local/bin/nginx_status_metrics.sh << 'SCRIPT'
#!/bin/bash
# Count HTTP status classes from the last 60 lines of the nginx access log.
# Writes a textfile-collector .prom file that node_exporter exposes.
LOG=/var/log/nginx/access.log
OUTFILE=/var/lib/node_exporter/textfile_collector/nginx_status.prom
TMPFILE="$${OUTFILE}.tmp"

if [ ! -f "$${LOG}" ]; then
  exit 0
fi

COUNT_2XX=$(tail -60 "$${LOG}" | awk '$9 ~ /^2/ {c++} END {print c+0}')
COUNT_4XX=$(tail -60 "$${LOG}" | awk '$9 ~ /^4/ {c++} END {print c+0}')
COUNT_5XX=$(tail -60 "$${LOG}" | awk '$9 ~ /^5/ {c++} END {print c+0}')

cat > "$${TMPFILE}" << EOF
# HELP techstream_http_requests_total Total HTTP requests by status class
# TYPE techstream_http_requests_total counter
techstream_http_requests_total{status="2xx"} $${COUNT_2XX}
techstream_http_requests_total{status="4xx"} $${COUNT_4XX}
techstream_http_requests_total{status="5xx"} $${COUNT_5XX}
EOF
mv "$${TMPFILE}" "$${OUTFILE}"
SCRIPT
chmod +x /usr/local/bin/nginx_status_metrics.sh

# systemd timer to run every 15 s (cron minimum granularity is 1 min, too coarse)
cat > /etc/systemd/system/nginx-status-metrics.service << 'SYSD'
[Unit]
Description=Update nginx status metrics for node_exporter textfile collector

[Service]
Type=oneshot
User=root
ExecStart=/usr/local/bin/nginx_status_metrics.sh
SYSD

cat > /etc/systemd/system/nginx-status-metrics.timer << 'SYSD'
[Unit]
Description=Run nginx status metrics collector every 15 seconds

[Timer]
OnBootSec=30s
OnUnitActiveSec=15s
AccuracySec=1s

[Install]
WantedBy=timers.target
SYSD

systemctl daemon-reload
systemctl enable nginx-status-metrics.timer
systemctl start nginx-status-metrics.timer

# Run once immediately so the file exists before the first Prometheus scrape
/usr/local/bin/nginx_status_metrics.sh || true
  USERDATA
}

resource "aws_launch_template" "app" {
  name_prefix   = "${var.name_prefix}-lt-"
  image_id      = data.aws_ami.al2023.id
  instance_type = var.instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  vpc_security_group_ids = [aws_security_group.app.id]

  user_data = base64encode(local.user_data)

  # EBS root volume — encrypted at rest
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # IMDSv2 required — prevents SSRF-via-metadata attacks
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.name_prefix}-app"
      Project = "techstream"
      Env     = "prod"
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name    = "${var.name_prefix}-app-vol"
      Project = "techstream"
      Env     = "prod"
    }
  }

  tags = { Name = "${var.name_prefix}-lt" }

  lifecycle {
    create_before_destroy = true
  }
}

# ---- Auto Scaling Group ----
resource "aws_autoscaling_group" "app" {
  name                      = "${var.name_prefix}-asg"
  desired_capacity          = 2
  min_size                  = 1
  max_size                  = 4
  vpc_zone_identifier       = var.app_subnet_ids
  target_group_arns         = [var.alb_target_group_arn]
  health_check_type         = "ELB"
  health_check_grace_period = 120

  launch_template {
    id      = aws_launch_template.app.id
    version = tostring(aws_launch_template.app.latest_version)
  }

  # Rolling instance refresh: replace instances when the launch template changes
  # while keeping >= 50% healthy — zero-downtime updates.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.name_prefix}-app"
    propagate_at_launch = true
  }

  tag {
    key                 = "Project"
    value               = "techstream"
    propagate_at_launch = true
  }

  tag {
    key                 = "Env"
    value               = "prod"
    propagate_at_launch = true
  }

  lifecycle {
    create_before_destroy = true
  }
}

# ---- Scheduled scaling: overnight cost reduction ----
# Scale to 0 at 22:00 UTC and back to 2 at 07:00 UTC daily.
# Saves ~9 hours/day of EC2 cost during the lab period.
resource "aws_autoscaling_schedule" "scale_in_night" {
  scheduled_action_name  = "${var.name_prefix}-scale-in-night"
  autoscaling_group_name = aws_autoscaling_group.app.name
  recurrence             = "0 22 * * *"
  min_size               = 0
  max_size               = 4
  desired_capacity       = 0
}

resource "aws_autoscaling_schedule" "scale_out_morning" {
  scheduled_action_name  = "${var.name_prefix}-scale-out-morning"
  autoscaling_group_name = aws_autoscaling_group.app.name
  recurrence             = "0 7 * * *"
  min_size               = 1
  max_size               = 4
  desired_capacity       = 2
}
