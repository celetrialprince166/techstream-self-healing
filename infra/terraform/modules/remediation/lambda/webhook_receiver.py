"""
webhook_receiver.py — TechStream Phase 4 self-healing

Receives Alertmanager webhook payloads from the Function URL, filters for
HighErrorRate firing alerts, and publishes a structured event onto the
TechStream EventBridge custom bus so the EventBridge rule can route it to the
remediation Lambda.

Alertmanager format: https://prometheus.io/docs/alerting/latest/notifications/
"""
import hashlib
import hmac
import json
import os
import boto3
import logging

logger = logging.getLogger()
logger.setLevel(logging.INFO)


def handler(event, context):
    body_str = event.get("body") or "{}"
    try:
        body = json.loads(body_str)
    except (json.JSONDecodeError, TypeError):
        logger.warning("Received non-JSON body")
        return {"statusCode": 400, "body": "bad request"}

    # Optional HMAC verification — enabled when ALERTMANAGER_SECRET_TOKEN is set
    secret_token = os.environ.get("ALERTMANAGER_SECRET_TOKEN", "")
    if secret_token:
        provided_key = (event.get("headers") or {}).get("X-Alertmanager-Key", "")
        expected = hmac.new(
            secret_token.encode("utf-8"),
            body_str.encode("utf-8"),
            hashlib.sha256,
        ).hexdigest()
        if not hmac.compare_digest(provided_key, expected):
            logger.warning(json.dumps({"event": "webhook_auth_failed", "reason": "HMAC mismatch"}))
            return {"statusCode": 403, "body": json.dumps({"error": "forbidden"})}

    alerts = body.get("alerts", [])
    dispatched = 0
    eb = boto3.client("events")
    bus_name = os.environ["EVENT_BUS_NAME"]

    for alert in alerts:
        name = alert.get("labels", {}).get("alertname", "")
        status = alert.get("status", "")
        logger.info(json.dumps({"received_alert": name, "status": status}))

        if name == "HighErrorRate" and status == "firing":
            eb.put_events(
                Entries=[
                    {
                        "Source": "techstream.alerts",
                        "DetailType": "HighErrorRate",
                        "Detail": json.dumps(
                            {
                                "alertname": name,
                                "status": status,
                                "labels": alert.get("labels", {}),
                                "annotations": alert.get("annotations", {}),
                                "startsAt": alert.get("startsAt", ""),
                                "generatorURL": alert.get("generatorURL", ""),
                            }
                        ),
                        "EventBusName": bus_name,
                    }
                ]
            )
            dispatched += 1
            logger.info(
                json.dumps(
                    {
                        "event": "dispatched_to_eventbridge",
                        "alertname": name,
                        "bus": bus_name,
                    }
                )
            )

    return {
        "statusCode": 200,
        "body": json.dumps({"received": len(alerts), "dispatched": dispatched}),
    }
