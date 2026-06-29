# ---------------------------------------------------------------------------
# TechStream monitoring module — Prometheus + Grafana + Alertmanager
#
# Architecture:
#   - Single t3.small in a public subnet: Grafana (port 3000) needs to be
#     reachable from the browser; Prometheus (9090) and Alertmanager (9093)
#     are scoped to the VPC CIDR only.
#   - Prometheus EC2 SD discovers app instances by tag (Project=techstream).
#   - Blackbox exporter probes the ALB health endpoint for the Latency signal.
#   - The HighErrorRate alert evaluates techstream_http_requests_total written
#     by the textfile-collector on each app instance (Phase 4 trigger).
#   - Alertmanager webhook-stub on localhost:9099 is replaced in Phase 4.
#   - IMDSv2 required, SSM-only, encrypted gp3 EBS.
# ---------------------------------------------------------------------------

data "aws_ami" "al2023_monitoring" {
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

data "aws_iam_policy_document" "monitoring_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  name               = "${var.name_prefix}-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume.json
  tags               = { Name = "${var.name_prefix}-monitoring-role" }
}

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# ec2:DescribeInstances — required for Prometheus EC2 SD; resource-level
# restrictions are not supported for Describe* actions (AWS limitation).
resource "aws_iam_role_policy" "monitoring_ec2_sd" {
  name = "${var.name_prefix}-monitoring-ec2-sd"
  role = aws_iam_role.monitoring.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "PrometheusEC2SD"
      Effect   = "Allow"
      Action   = ["ec2:DescribeInstances"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${var.name_prefix}-monitoring-profile"
  role = aws_iam_role.monitoring.name
  tags = { Name = "${var.name_prefix}-monitoring-profile" }
}

resource "aws_ssm_parameter" "grafana_password" {
  name        = "/${var.name_prefix}/grafana/admin-password"
  description = "Grafana admin password — set by Terraform, read by the instance at startup."
  type        = "SecureString"
  value       = var.grafana_admin_password

  tags = {
    Name    = "${var.name_prefix}-grafana-password"
    Project = "techstream"
  }
}

resource "aws_iam_role_policy" "monitoring_ssm_read" {
  name = "${var.name_prefix}-monitoring-ssm-read"
  role = aws_iam_role.monitoring.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameter", "ssm:GetParametersByPath"]
      Resource = "arn:aws:ssm:*:*:parameter/${var.name_prefix}/*"
    }]
  })
}

resource "aws_security_group" "monitoring" {
  name        = "${var.name_prefix}-monitoring-sg"
  description = "Monitoring: Grafana from internet; Prometheus and Alertmanager from VPC"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.name_prefix}-monitoring-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "monitoring_grafana" {
  security_group_id = aws_security_group.monitoring.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 3000
  to_port           = 3000
  ip_protocol       = "tcp"
  description       = "Grafana from internet for dashboard access"
}

resource "aws_vpc_security_group_ingress_rule" "monitoring_prometheus" {
  security_group_id = aws_security_group.monitoring.id
  cidr_ipv4         = var.vpc_cidr
  from_port         = 9090
  to_port           = 9090
  ip_protocol       = "tcp"
  description       = "Prometheus UI from VPC only"
}

resource "aws_vpc_security_group_ingress_rule" "monitoring_alertmanager" {
  security_group_id = aws_security_group.monitoring.id
  cidr_ipv4         = var.vpc_cidr
  from_port         = 9093
  to_port           = 9093
  ip_protocol       = "tcp"
  description       = "Alertmanager UI from VPC only"
}

resource "aws_vpc_security_group_egress_rule" "monitoring_all_out" {
  security_group_id = aws_security_group.monitoring.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "All outbound for EC2 SD API calls and scraping"
}

locals {
  monitoring_user_data = <<-USERDATA
#!/bin/bash
set -euxo pipefail
dnf update -y

useradd --no-create-home --shell /bin/false prometheus   2>/dev/null || true
useradd --no-create-home --shell /bin/false alertmanager 2>/dev/null || true
useradd --no-create-home --shell /bin/false blackbox     2>/dev/null || true

# --- Prometheus 2.53.2 ---
PVER="2.53.2"
PSHA="60c126740c9cf1206b1e72150dd17914f1c3309bb7dc78a31d4670197ed4fa69"
mkdir -p /etc/prometheus /var/lib/prometheus
cd /tmp
curl -fsSL -o prometheus-$${PVER}.tar.gz "https://github.com/prometheus/prometheus/releases/download/v$${PVER}/prometheus-$${PVER}.linux-amd64.tar.gz"
echo "$${PSHA}  prometheus-$${PVER}.tar.gz" | sha256sum -c -
tar xfz prometheus-$${PVER}.tar.gz
cp prometheus-$${PVER}.linux-amd64/prometheus /usr/local/bin/
cp prometheus-$${PVER}.linux-amd64/promtool   /usr/local/bin/
cp -r prometheus-$${PVER}.linux-amd64/consoles          /etc/prometheus/
cp -r prometheus-$${PVER}.linux-amd64/console_libraries /etc/prometheus/
chown -R prometheus:prometheus /etc/prometheus /var/lib/prometheus
rm -rf /tmp/prometheus-$${PVER}*

cat > /etc/prometheus/prometheus.yml << 'PEOF'
global:
  scrape_interval: 15s
  evaluation_interval: 15s
rule_files:
  - /etc/prometheus/alert_rules.yml
alerting:
  alertmanagers:
    - static_configs:
        - targets: ['localhost:9093']
scrape_configs:
  - job_name: node_exporter
    ec2_sd_configs:
      - region: us-east-1
        port: 9100
        filters:
          - name: tag:Project
            values: [techstream]
          - name: tag:Env
            values: [prod]
    relabel_configs:
      - source_labels: [__meta_ec2_private_ip]
        target_label: instance
      - source_labels: [__meta_ec2_tag_Name]
        target_label: name
  - job_name: nginx
    ec2_sd_configs:
      - region: us-east-1
        port: 9113
        filters:
          - name: tag:Project
            values: [techstream]
          - name: tag:Env
            values: [prod]
    relabel_configs:
      - source_labels: [__meta_ec2_private_ip]
        target_label: instance
  - job_name: blackbox_http
    metrics_path: /probe
    params:
      module: [http_2xx]
    static_configs:
      - targets:
          - http://__ALB_DNS__/api/health/
    relabel_configs:
      - source_labels: [__address__]
        target_label: __param_target
      - source_labels: [__param_target]
        target_label: instance
      - target_label: __address__
        replacement: localhost:9115
PEOF
sed -i 's|__ALB_DNS__|${var.alb_dns}|g' /etc/prometheus/prometheus.yml
chown prometheus:prometheus /etc/prometheus/prometheus.yml

cat > /etc/prometheus/alert_rules.yml << 'AEOF'
groups:
  - name: techstream.golden_signals
    interval: 15s
    rules:
      - alert: HighErrorRate
        expr: |
          (sum(increase(techstream_http_requests_total{status="5xx"}[2m]))
           / (sum(increase(techstream_http_requests_total[2m])) + 1)) > ${var.error_rate_threshold}
        for: 1m
        labels:
          severity: critical
          component: techstream-app
        annotations:
          summary: "HTTP error rate exceeds 5%"
          description: "5xx fraction above 5% for 1m - Phase 4 remediation should fire"
          runbook: "EventBridge -> Lambda -> SSM restart or ASG scale-out"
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
AEOF
chown prometheus:prometheus /etc/prometheus/alert_rules.yml

cat > /etc/systemd/system/prometheus.service << 'SEOF'
[Unit]
Description=Prometheus
After=network.target
[Service]
User=prometheus
ExecStart=/usr/local/bin/prometheus \
  --config.file=/etc/prometheus/prometheus.yml \
  --storage.tsdb.path=/var/lib/prometheus \
  --web.console.templates=/etc/prometheus/consoles \
  --web.console.libraries=/etc/prometheus/console_libraries \
  --web.listen-address=0.0.0.0:9090 \
  --storage.tsdb.retention.time=15d
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
SEOF
systemctl daemon-reload && systemctl enable prometheus && systemctl start prometheus

# --- Alertmanager 0.27.0 ---
AVER="0.27.0"
ASHA="23c3f5a3c73de91dbaec419f3c492bef636deb02680808e5d842e6553aa16074"
mkdir -p /etc/alertmanager /var/lib/alertmanager
cd /tmp
curl -fsSL -o alertmanager-$${AVER}.tar.gz "https://github.com/prometheus/alertmanager/releases/download/v$${AVER}/alertmanager-$${AVER}.linux-amd64.tar.gz"
echo "$${ASHA}  alertmanager-$${AVER}.tar.gz" | sha256sum -c -
tar xfz alertmanager-$${AVER}.tar.gz
cp alertmanager-$${AVER}.linux-amd64/alertmanager /usr/local/bin/
cp alertmanager-$${AVER}.linux-amd64/amtool        /usr/local/bin/
chown -R alertmanager:alertmanager /etc/alertmanager /var/lib/alertmanager
rm -rf /tmp/alertmanager-$${AVER}*

cat > /etc/alertmanager/alertmanager.yml << 'AMEOF'
global:
  resolve_timeout: 5m
route:
  group_by: [alertname, component]
  group_wait: 10s
  group_interval: 30s
  repeat_interval: 1h
  receiver: webhook-stub
  routes:
    - matchers:
        - severity = critical
      receiver: webhook-stub
receivers:
  - name: webhook-stub
    webhook_configs:
      - url: ${var.webhook_url}
        send_resolved: true
inhibit_rules:
  - source_matchers: [severity = critical]
    target_matchers: [severity = warning]
    equal: [alertname, instance]
AMEOF
chown alertmanager:alertmanager /etc/alertmanager/alertmanager.yml

cat > /etc/systemd/system/alertmanager.service << 'SEOF'
[Unit]
Description=Alertmanager
After=network.target
[Service]
User=alertmanager
ExecStart=/usr/local/bin/alertmanager \
  --config.file=/etc/alertmanager/alertmanager.yml \
  --storage.path=/var/lib/alertmanager \
  --web.listen-address=0.0.0.0:9093
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
SEOF
systemctl daemon-reload && systemctl enable alertmanager && systemctl start alertmanager

# --- Blackbox exporter 0.25.0 ---
BVER="0.25.0"
BSHA="c651ced6405c5e0cd292a400f47ae9b34f431f16c7bb098afbcd38f710144640"
mkdir -p /etc/blackbox_exporter
cd /tmp
curl -fsSL -o blackbox-$${BVER}.tar.gz "https://github.com/prometheus/blackbox_exporter/releases/download/v$${BVER}/blackbox_exporter-$${BVER}.linux-amd64.tar.gz"
echo "$${BSHA}  blackbox-$${BVER}.tar.gz" | sha256sum -c -
tar xfz blackbox-$${BVER}.tar.gz
cp blackbox_exporter-$${BVER}.linux-amd64/blackbox_exporter /usr/local/bin/
rm -rf /tmp/blackbox*

cat > /etc/blackbox_exporter/blackbox.yml << 'BBEOF'
modules:
  http_2xx:
    prober: http
    timeout: 5s
    http:
      valid_status_codes: [200]
      method: GET
      preferred_ip_protocol: ip4
BBEOF

cat > /etc/systemd/system/blackbox_exporter.service << 'SEOF'
[Unit]
Description=Blackbox Exporter
After=network.target
[Service]
User=blackbox
ExecStart=/usr/local/bin/blackbox_exporter \
  --config.file=/etc/blackbox_exporter/blackbox.yml \
  --web.listen-address=0.0.0.0:9115
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
SEOF
systemctl daemon-reload && systemctl enable blackbox_exporter && systemctl start blackbox_exporter

# --- Grafana 11.1.0 ---
cat > /etc/yum.repos.d/grafana.repo << 'REOF'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
REOF
dnf install -y "grafana-11.1.0"

# Fetch Grafana admin password from SSM (never stored in plaintext)
GRAFANA_PASS=$(aws ssm get-parameter \
    --name "/${var.name_prefix}/grafana/admin-password" \
    --with-decryption \
    --query Parameter.Value \
    --output text \
    --region ${var.region_name})
mkdir -p /etc/systemd/system/grafana-server.service.d
cat > /etc/systemd/system/grafana-server.service.d/override.conf << 'GEOF'
[Service]
Environment="GF_SECURITY_ADMIN_PASSWORD=GRAFANA_PASS_PLACEHOLDER"
Environment="GF_USERS_ALLOW_SIGN_UP=false"
Environment="GF_AUTH_ANONYMOUS_ENABLED=false"
GEOF
sed -i "s/GRAFANA_PASS_PLACEHOLDER/$${GRAFANA_PASS}/" /etc/systemd/system/grafana-server.service.d/override.conf

mkdir -p /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards /var/lib/grafana/dashboards

cat > /etc/grafana/provisioning/datasources/prometheus.yml << 'DEOF'
apiVersion: 1
datasources:
  - name: Prometheus
    type: prometheus
    uid: techstream-prometheus
    access: proxy
    url: http://localhost:9090
    isDefault: true
    editable: false
    jsonData:
      timeInterval: 15s
DEOF

cat > /etc/grafana/provisioning/dashboards/golden-signals.yml << 'PEOF'
apiVersion: 1
providers:
  - name: TechStream
    type: file
    disableDeletion: true
    updateIntervalSeconds: 30
    options:
      path: /var/lib/grafana/dashboards
PEOF

cat > /var/lib/grafana/dashboards/golden-signals.json << 'JEOF'
{"uid":"techstream-golden-signals","title":"TechStream - Golden Signals","tags":["techstream","golden-signals"],"timezone":"browser","schemaVersion":38,"version":1,"refresh":"15s","time":{"from":"now-30m","to":"now"},"panels":[{"id":1,"title":"Latency - ALB Probe Duration (s)","description":"Golden Signal 1: HTTP probe duration from Blackbox exporter hitting the ALB health endpoint every 15s.","type":"timeseries","gridPos":{"h":8,"w":12,"x":0,"y":0},"targets":[{"expr":"probe_duration_seconds{job=\"blackbox_http\"}","legendFormat":"probe duration","refId":"A"}],"fieldConfig":{"defaults":{"unit":"s","custom":{"lineWidth":2,"fillOpacity":10}}},"options":{"tooltip":{"mode":"single"}}},{"id":2,"title":"Traffic - nginx Connections/s","description":"Golden Signal 2: Rate of new connections accepted by nginx across all app instances.","type":"timeseries","gridPos":{"h":8,"w":12,"x":12,"y":0},"targets":[{"expr":"sum(rate(nginx_connections_accepted[1m]))","legendFormat":"conn/s","refId":"A"}],"fieldConfig":{"defaults":{"unit":"connps","custom":{"lineWidth":2,"fillOpacity":10}}},"options":{"tooltip":{"mode":"single"}}},{"id":3,"title":"Errors - HTTP 5xx Rate %","description":"Golden Signal 3: Fraction of requests returning 5xx. Alert fires at >5% for 1 minute (Phase 4 self-healing trigger).","type":"timeseries","gridPos":{"h":8,"w":12,"x":0,"y":8},"targets":[{"expr":"(sum(rate(techstream_http_requests_total{status=\"5xx\"}[2m]))/(sum(rate(techstream_http_requests_total[2m]))+0.001))*100","legendFormat":"5xx rate %","refId":"A"}],"fieldConfig":{"defaults":{"unit":"percent","custom":{"lineWidth":2,"fillOpacity":20},"thresholds":{"mode":"absolute","steps":[{"color":"green","value":null},{"color":"yellow","value":2},{"color":"red","value":5}]}}},"options":{"tooltip":{"mode":"single"}}},{"id":4,"title":"Saturation - CPU Usage %","description":"Golden Signal 4: CPU utilisation per app instance. The Phase 3 chaos spike shows up here above 80%.","type":"timeseries","gridPos":{"h":8,"w":12,"x":12,"y":8},"targets":[{"expr":"100-(avg by(instance)(rate(node_cpu_seconds_total{mode=\"idle\"}[2m]))*100)","legendFormat":"{{instance}}","refId":"A"}],"fieldConfig":{"defaults":{"unit":"percent","min":0,"max":100,"custom":{"lineWidth":2,"fillOpacity":10},"thresholds":{"mode":"absolute","steps":[{"color":"green","value":null},{"color":"yellow","value":70},{"color":"red","value":85}]}}},"options":{"tooltip":{"mode":"multi"}}}]}
JEOF

chown -R grafana:grafana /var/lib/grafana /etc/grafana/provisioning
systemctl daemon-reload && systemctl enable grafana-server && systemctl start grafana-server

promtool check config /etc/prometheus/prometheus.yml
promtool check rules  /etc/prometheus/alert_rules.yml
echo "TechStream Phase 2 monitoring ready" > /var/log/techstream-monitoring-ready.log
  USERDATA
}

resource "aws_instance" "monitoring" {
  ami                         = data.aws_ami.al2023_monitoring.id
  instance_type               = var.instance_type
  subnet_id                   = var.public_subnet_id
  vpc_security_group_ids      = [aws_security_group.monitoring.id]
  iam_instance_profile        = aws_iam_instance_profile.monitoring.name
  associate_public_ip_address = true

  user_data_base64 = base64encode(local.monitoring_user_data)

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name    = "${var.name_prefix}-monitoring"
    Project = "techstream"
    Env     = "prod"
    Role    = "monitoring"
  }

  lifecycle {
    create_before_destroy = true
  }
}
