#!/usr/bin/env bash
# chaos/inject.sh — TechStream self-healing lab chaos injector
#
# Injects a controlled, reversible incident into the live app instances via
# AWS SSM Run Command. Two modes:
#
#   cpu    — pegs all CPUs via stress-ng for the specified duration.
#            Saturation signal spikes; HighCpuSaturation alert may fire.
#
#   errors — modifies /etc/nginx/conf.d/techstream.conf to return HTTP 500
#            for all traffic (except the ALB health-check path). Error Rate
#            climbs past 5%; HighErrorRate alert fires after 1 minute →
#            Phase 4 self-healing triggers. Original config is restored
#            automatically at the end of the duration.
#
# Usage:
#   ./chaos/inject.sh --mode cpu    [--duration 120]
#   ./chaos/inject.sh --mode errors [--duration 120] [--alb <dns>]
#   ./chaos/inject.sh --mode errors --duration 90 \
#       --alb techstream-prod-alb-1508398100.us-east-1.elb.amazonaws.com
#
# MTTR anchors printed to stdout:
#   INCIDENT_START <iso8601>
#   INCIDENT_END   <iso8601>

set -euo pipefail

# ── Defaults ──────────────────────────────────────────────────────────────────
ASG_NAME="techstream-prod-asg"
REGION="us-east-1"
MODE=""
DURATION=120   # seconds chaos injection is active
ALB_DNS=""     # auto-detected from terraform output when empty

# ── CLI parsing ───────────────────────────────────────────────────────────────
usage() {
    sed -n '/^# Usage:/,/^#$/p' "$0" | sed 's/^# \?//'
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)     MODE="$2";     shift 2 ;;
        --duration) DURATION="$2"; shift 2 ;;
        --asg)      ASG_NAME="$2"; shift 2 ;;
        --alb)      ALB_DNS="$2";  shift 2 ;;
        --region)   REGION="$2";   shift 2 ;;
        --help|-h)  usage ;;
        *) echo "Unknown flag: $1"; usage ;;
    esac
done

[[ -z "$MODE" ]] && { echo "ERROR: --mode is required (cpu|errors)"; usage; }
[[ "$MODE" != "cpu" && "$MODE" != "errors" ]] && {
    echo "ERROR: --mode must be 'cpu' or 'errors'"; usage
}

# ── Helpers ───────────────────────────────────────────────────────────────────
ts()  { date -u +"%Y-%m-%dT%H:%M:%SZ"; }
log() { echo "[$(ts)] $*"; }

get_instances() {
    aws autoscaling describe-auto-scaling-groups \
        --region "$REGION" \
        --auto-scaling-group-names "$ASG_NAME" \
        --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" \
        --output text | tr '\t' ' '
}

# Send a single SSM command to all target instances.
# Prints the command ID.
send_ssm() {
    local ids="$1" cmd="$2" comment="${3:-chaos}"
    # shellcheck disable=SC2086
    aws ssm send-command \
        --region "$REGION" \
        --instance-ids $ids \
        --document-name "AWS-RunShellScript" \
        --parameters "commands=[\"$cmd\"]" \
        --timeout-seconds $((DURATION + 120)) \
        --comment "$comment" \
        --query "Command.CommandId" --output text
}

# Poll until every instance reports a terminal SSM status.
wait_ssm() {
    local cmd_id="$1" ids="$2"
    log "  Waiting on SSM command $cmd_id ..."
    for id in $ids; do
        local st="InProgress" attempts=0
        while [[ "$st" == "InProgress" || "$st" == "Pending" || "$st" == "Delayed" ]]; do
            sleep 5
            attempts=$((attempts + 1))
            st=$(aws ssm get-command-invocation \
                --region "$REGION" --command-id "$cmd_id" --instance-id "$id" \
                --query "Status" --output text 2>/dev/null || echo "InProgress")
            [[ $attempts -gt 72 ]] && { log "  TIMEOUT on $id"; break; }
        done
        log "  $id → $st"
    done
}

resolve_alb() {
    if [[ -z "$ALB_DNS" ]]; then
        local tf_dir
        tf_dir="$(cd "$(dirname "$0")/.." && pwd)/infra/terraform/envs/prod"
        if [[ -d "$tf_dir" ]]; then
            ALB_DNS=$(terraform -chdir="$tf_dir" output -raw alb_dns_name 2>/dev/null || true)
        fi
    fi
    if [[ -z "$ALB_DNS" ]]; then
        log "WARNING: ALB DNS not resolved. Pass --alb <dns> to enable traffic generation."
    else
        log "  ALB: $ALB_DNS"
    fi
}

# ── CPU mode ──────────────────────────────────────────────────────────────────
run_cpu() {
    log "━━━ CPU CHAOS  mode=cpu  duration=${DURATION}s ━━━"
    echo "INCIDENT_START $(ts)  mode=cpu  asg=$ASG_NAME"

    # Install stress-ng if absent, then saturate all CPUs for the duration.
    local cmd="rpm -q stress-ng 2>/dev/null || yum install -y stress-ng >/dev/null 2>&1; \
echo CPU_CHAOS_START \$(date -u +%Y-%m-%dT%H:%M:%SZ); \
stress-ng --cpu \$(nproc) --timeout ${DURATION}s --metrics-brief 2>&1 | tail -5; \
echo CPU_CHAOS_STOP \$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    local cmd_id
    cmd_id=$(send_ssm "$IDS" "$cmd" "techstream-chaos-cpu")
    log "  SSM command: $cmd_id"
    log ""
    log "  Grafana → Saturation - CPU Usage % should spike to ~100% within 30s"
    log "  HighCpuSaturation alert fires if CPU > 80% sustained for 2 minutes"
    log ""
    wait_ssm "$cmd_id" "$IDS"

    echo "INCIDENT_END $(ts)  mode=cpu"
    log "CPU stress complete — instances returning to baseline"
}

# ── Errors mode ───────────────────────────────────────────────────────────────
run_errors() {
    log "━━━ ERROR CHAOS  mode=errors  duration=${DURATION}s ━━━"
    echo "INCIDENT_START $(ts)  mode=errors  asg=$ASG_NAME"

    # Chaos nginx config — keeps /api/health/ at 200 (ALB health check passes,
    # instances stay InService) and returns 500 for everything else.
    # stub_status preserved on localhost:8080 for the nginx exporter.
    local chaos_conf
    chaos_conf=$(cat <<'NGINX_CONF'
server {
    listen 80 default_server;
    server_name _;
    access_log /var/log/nginx/access.log combined;

    # ALB health check: must keep returning 200 so instances stay in service
    location /api/health/ {
        default_type application/json;
        return 200 '{"status":"healthy","service":"techstream-app"}';
    }

    # All other requests: 500 (chaos)
    location / {
        default_type text/plain;
        return 500 "chaos injection active";
    }
}

server {
    listen 127.0.0.1:8080;
    server_name localhost;
    location /nginx_status {
        stub_status on;
        allow 127.0.0.1;
        deny all;
    }
}
NGINX_CONF
)

    local chaos_b64
    chaos_b64=$(printf '%s' "$chaos_conf" | base64 -w 0)

    # ── 1. Deploy chaos config ──
    log "Step 1/4 — injecting chaos nginx config (500 for all non-health requests)"
    local inject_cmd="cp /etc/nginx/conf.d/techstream.conf /tmp/techstream.conf.chaos_bak && \
printf '%s' $chaos_b64 | base64 -d > /etc/nginx/conf.d/techstream.conf && \
nginx -t && nginx -s reload && \
echo CHAOS_INJECT_OK \$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    local inject_id
    inject_id=$(send_ssm "$IDS" "$inject_cmd" "techstream-chaos-inject")
    log "  SSM inject command: $inject_id"
    wait_ssm "$inject_id" "$IDS"

    # ── 2. Generate traffic so 500s appear in the access log ──
    log "Step 2/4 — generating HTTP traffic (creates 5xx access-log entries)"
    if [[ -n "$ALB_DNS" ]]; then
        log "  Sending ~5 req/2s to http://$ALB_DNS/ for ${DURATION}s"
        local end_time=$(( $(date +%s) + DURATION ))
        local total=0
        while [[ $(date +%s) -lt $end_time ]]; do
            for _ in 1 2 3 4 5; do
                curl -s -o /dev/null --max-time 3 "http://$ALB_DNS/" &
            done
            wait
            total=$((total + 5))
            sleep 2
        done
        log "  Sent ~$total requests"
    else
        log "  No ALB DNS — sleeping ${DURATION}s without traffic generation"
        log "  (Pass --alb <dns> so access-log entries drive the error-rate metric)"
        sleep "$DURATION"
    fi

    log ""
    log "  Grafana → Errors - HTTP 5xx Rate % should show > 5%"
    log "  HighErrorRate alert fires after 1 minute → Phase 4 self-healing triggers"
    log ""

    # ── 3. Restore original config ──
    log "Step 3/4 — restoring original nginx config"
    local restore_cmd="cp /tmp/techstream.conf.chaos_bak /etc/nginx/conf.d/techstream.conf && \
nginx -t && nginx -s reload && \
echo CHAOS_RESTORE_OK \$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    local restore_id
    restore_id=$(send_ssm "$IDS" "$restore_cmd" "techstream-chaos-restore")
    log "  SSM restore command: $restore_id"
    wait_ssm "$restore_id" "$IDS"

    echo "INCIDENT_END $(ts)  mode=errors"
    log "Step 4/4 — nginx restored; service healthy again"
    log "  Error rate will drop to 0% within the 2-minute Prometheus window"
    log "  HighErrorRate alert resolves; self-healing completes"
}

# ── Main ──────────────────────────────────────────────────────────────────────
log "TechStream chaos injector  mode=$MODE  duration=${DURATION}s  asg=$ASG_NAME  region=$REGION"

IDS=$(get_instances)
[[ -z "$IDS" ]] && {
    log "ERROR: No InService instances found in ASG '$ASG_NAME' (region $REGION)"
    exit 1
}
log "  InService instances: $IDS"

[[ "$MODE" == "errors" ]] && resolve_alb

case "$MODE" in
    cpu)    run_cpu ;;
    errors) run_errors ;;
esac

log "Chaos run complete."
MONITORING_IP=$(aws ec2 describe-instances \
    --region "$REGION" \
    --filters "Name=tag:Name,Values=techstream-prod-monitoring" \
              "Name=instance-state-name,Values=running" \
    --query "Reservations[0].Instances[0].PublicIpAddress" \
    --output text 2>/dev/null || echo "")
if [[ -n "$MONITORING_IP" && "$MONITORING_IP" != "None" ]]; then
    log "  Grafana: http://${MONITORING_IP}:3000/d/techstream-golden-signals/techstream-golden-signals"
fi
