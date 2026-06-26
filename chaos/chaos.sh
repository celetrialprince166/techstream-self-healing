#!/usr/bin/env bash
# TechStream chaos injector — STUB. Build in Phase 3 (chaos-engineering skill).
# Usage (intended): ./chaos.sh cpu  --target <instance|alb> --duration 120
#                   ./chaos.sh http500 --target <alb-dns> --duration 120 --rate 50
set -euo pipefail
echo "INCIDENT START $(date -u +%FT%TZ) mode=${1:-?}"   # anchor for MTTR
# TODO: cpu mode -> stress-ng --cpu N --timeout <dur> on the target instance (via SSM)
# TODO: http500 mode -> drive 5xx past 5% error rate for <dur>, then stop
echo "INCIDENT END   $(date -u +%FT%TZ)"
