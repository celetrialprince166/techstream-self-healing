"""
remediation.py — TechStream Phase 4 self-healing

Triggered by EventBridge when a HighErrorRate event arrives.  Discovers all
InService instances in the ASG, then issues an SSM Run Command that:

  1. Restores the known-good nginx config from the chaos backup
     (at /tmp/techstream.conf.chaos_bak, placed there by inject.sh).
  2. Falls back to `systemctl restart nginx` if no backup exists.

This is idempotent: running it twice on a healthy instance is harmless.
Every action is logged as structured JSON for downstream AI-RCA (Phase 5).
"""
import json
import os
import boto3
import logging
from datetime import datetime, timezone

logger = logging.getLogger()
logger.setLevel(logging.INFO)

HEAL_CMD = (
    "if [ -f /tmp/techstream.conf.chaos_bak ]; then "
    "  cp /tmp/techstream.conf.chaos_bak /etc/nginx/conf.d/techstream.conf && "
    "  nginx -t && nginx -s reload && "
    "  echo SELF_HEAL_RESTORED_CONFIG $(date -u +%Y-%m-%dT%H:%M:%SZ); "
    "else "
    "  systemctl restart nginx && "
    "  echo SELF_HEAL_RESTARTED_NGINX $(date -u +%Y-%m-%dT%H:%M:%SZ); "
    "fi"
)


def handler(event, context):
    region = os.environ["AWS_REGION"]
    asg_name = os.environ["ASG_NAME"]
    now = datetime.now(timezone.utc).isoformat()

    logger.info(
        json.dumps(
            {
                "event": "remediation_triggered",
                "trigger": event.get("detail", {}),
                "asg": asg_name,
                "timestamp": now,
            }
        )
    )

    # ── Discover InService instances ──────────────────────────────────────────
    asg = boto3.client("autoscaling", region_name=region)
    resp = asg.describe_auto_scaling_groups(AutoScalingGroupNames=[asg_name])
    groups = resp.get("AutoScalingGroups", [])
    if not groups:
        logger.error(json.dumps({"event": "asg_not_found", "asg": asg_name}))
        return {"status": "error", "reason": "ASG not found"}

    instance_ids = [
        i["InstanceId"]
        for i in groups[0]["Instances"]
        if i["LifecycleState"] == "InService"
    ]

    if not instance_ids:
        logger.error(
            json.dumps({"event": "no_inservice_instances", "asg": asg_name})
        )
        return {"status": "error", "reason": "no InService instances"}

    logger.info(
        json.dumps({"event": "instances_selected", "instances": instance_ids})
    )

    # ── Restore nginx config via SSM Run Command ──────────────────────────────
    ssm = boto3.client("ssm", region_name=region)
    cmd = ssm.send_command(
        InstanceIds=instance_ids,
        DocumentName="AWS-RunShellScript",
        Parameters={"commands": [HEAL_CMD]},
        Comment="TechStream auto-remediation: HighErrorRate",
    )

    cmd_id = cmd["Command"]["CommandId"]
    logger.info(
        json.dumps(
            {
                "event": "remediation_executed",
                "action": "nginx_config_restore_or_restart",
                "instances": instance_ids,
                "ssm_command_id": cmd_id,
                "timestamp": datetime.now(timezone.utc).isoformat(),
            }
        )
    )

    return {
        "status": "remediation_dispatched",
        "instances": instance_ids,
        "ssm_command_id": cmd_id,
    }
