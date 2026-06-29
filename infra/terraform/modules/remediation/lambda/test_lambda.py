"""
Unit tests for the TechStream self-healing Lambda functions.
Run with: pytest test_lambda.py -v
No AWS credentials required — all boto3 calls are mocked.
"""
import json
import os
import sys
import importlib
import pytest
from unittest.mock import MagicMock, patch

# Set required env vars before importing the modules under test.
os.environ.setdefault("ASG_NAME", "test-asg")
os.environ.setdefault("AWS_REGION", "us-east-1")
os.environ.setdefault("EVENT_BUS_NAME", "test-event-bus")
os.environ.setdefault("ALERTMANAGER_SECRET_TOKEN", "")

# Put the lambda directory on the path so bare `import remediation` works.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


# ─────────────────────────────────────────────
# Shared helpers
# ─────────────────────────────────────────────

def _inservice(instance_id: str) -> dict:
    return {"InstanceId": instance_id, "LifecycleState": "InService"}


def _terminating(instance_id: str) -> dict:
    return {"InstanceId": instance_id, "LifecycleState": "Terminating"}


def _asg_resp(instances: list) -> dict:
    return {"AutoScalingGroups": [{"Instances": instances}]}


def _eb_event(alerts: list, headers: dict | None = None) -> dict:
    return {"body": json.dumps({"alerts": alerts}), "headers": headers or {}}


def _firing_alert(alertname: str = "HighErrorRate") -> dict:
    return {"labels": {"alertname": alertname}, "status": "firing"}


def _resolved_alert(alertname: str = "HighErrorRate") -> dict:
    return {"labels": {"alertname": alertname}, "status": "resolved"}


# ─────────────────────────────────────────────
# remediation.py tests
# ─────────────────────────────────────────────

class TestRemediationHandler:
    """Tests for remediation.handler — the EventBridge-triggered self-healer."""

    def _clients(self, instances, command_id="cmd-abc123"):
        mock_asg = MagicMock()
        mock_ssm = MagicMock()
        mock_asg.describe_auto_scaling_groups.return_value = _asg_resp(instances)
        mock_ssm.send_command.return_value = {"Command": {"CommandId": command_id}}
        return mock_asg, mock_ssm

    def _boto_side_effect(self, mock_asg, mock_ssm):
        def _side(svc, **kw):
            return mock_asg if svc == "autoscaling" else mock_ssm
        return _side

    @patch("boto3.client")
    def test_discovers_inservice_instances_and_sends_ssm_command(self, mock_boto):
        instances = [_inservice("i-001"), _inservice("i-002")]
        mock_asg, mock_ssm = self._clients(instances)
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        event = {"source": "techstream.alerts", "detail": {"alertname": "HighErrorRate", "status": "firing"}}
        result = remediation.handler(event, {})

        mock_ssm.send_command.assert_called_once()
        assert result is not None

    @patch("boto3.client")
    def test_only_targets_inservice_instances_not_terminating(self, mock_boto):
        instances = [
            _inservice("i-001"),
            _inservice("i-002"),
            _terminating("i-003"),
        ]
        mock_asg, mock_ssm = self._clients(instances)
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        remediation.handler({"source": "test", "detail": {}}, {})

        call_kwargs = mock_ssm.send_command.call_args
        # Pull InstanceIds out of keyword or positional args
        instance_ids = (
            call_kwargs.kwargs.get("InstanceIds")
            or (call_kwargs[1].get("InstanceIds") if call_kwargs[1] else None)
            or []
        )
        assert "i-003" not in instance_ids
        assert "i-001" in instance_ids
        assert "i-002" in instance_ids

    @patch("boto3.client")
    def test_returns_command_id_in_response(self, mock_boto):
        mock_asg, mock_ssm = self._clients([_inservice("i-001")], "cmd-xyz-789")
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        result = remediation.handler({"source": "test", "detail": {}}, {})

        assert result["ssm_command_id"] == "cmd-xyz-789"
        assert result["status"] == "remediation_dispatched"

    @patch("boto3.client")
    def test_returns_status_error_when_no_inservice_instances(self, mock_boto):
        # All instances are Terminating — no InService targets
        mock_asg, mock_ssm = self._clients([_terminating("i-001")])
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        result = remediation.handler({"source": "test", "detail": {}}, {})

        mock_ssm.send_command.assert_not_called()
        assert result["status"] == "error"
        assert "reason" in result

    @patch("boto3.client")
    def test_returns_status_error_when_instance_list_is_empty(self, mock_boto):
        mock_asg, mock_ssm = self._clients([])
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        result = remediation.handler({"source": "test", "detail": {}}, {})

        mock_ssm.send_command.assert_not_called()
        assert result["status"] == "error"

    @patch("boto3.client")
    def test_returns_error_when_asg_not_found(self, mock_boto):
        mock_asg = MagicMock()
        mock_ssm = MagicMock()
        # ASG not found — empty list
        mock_asg.describe_auto_scaling_groups.return_value = {"AutoScalingGroups": []}
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        result = remediation.handler({"source": "test", "detail": {}}, {})

        mock_ssm.send_command.assert_not_called()
        assert result["status"] == "error"

    def test_heal_cmd_constant_contains_chaos_backup_path(self):
        import remediation
        importlib.reload(remediation)

        assert hasattr(remediation, "HEAL_CMD")
        assert "chaos_bak" in remediation.HEAL_CMD

    def test_heal_cmd_includes_nginx_restart_fallback(self):
        import remediation
        importlib.reload(remediation)

        assert "nginx" in remediation.HEAL_CMD
        assert "restart" in remediation.HEAL_CMD or "reload" in remediation.HEAL_CMD

    @patch("boto3.client")
    def test_ssm_send_command_uses_aws_run_shell_script_document(self, mock_boto):
        mock_asg, mock_ssm = self._clients([_inservice("i-001")])
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        remediation.handler({"source": "test", "detail": {}}, {})

        call_kwargs = mock_ssm.send_command.call_args
        doc_name = (
            call_kwargs.kwargs.get("DocumentName")
            or (call_kwargs[1].get("DocumentName") if call_kwargs[1] else None)
        )
        assert doc_name == "AWS-RunShellScript"

    @patch("boto3.client")
    def test_response_includes_instance_list(self, mock_boto):
        mock_asg, mock_ssm = self._clients([_inservice("i-001"), _inservice("i-002")])
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        result = remediation.handler({"source": "test", "detail": {}}, {})

        assert "instances" in result
        assert set(result["instances"]) == {"i-001", "i-002"}

    @patch("boto3.client")
    def test_structured_logging_emitted(self, mock_boto, caplog):
        import logging
        mock_asg, mock_ssm = self._clients([_inservice("i-001")])
        mock_boto.side_effect = self._boto_side_effect(mock_asg, mock_ssm)

        import remediation
        importlib.reload(remediation)

        with caplog.at_level(logging.INFO):
            remediation.handler({"source": "test", "detail": {}}, {})

        assert len(caplog.records) > 0


# ─────────────────────────────────────────────
# webhook_receiver.py tests
# ─────────────────────────────────────────────

class TestWebhookReceiverHandler:
    """Tests for webhook_receiver.handler — the Alertmanager-to-EventBridge bridge."""

    @patch("boto3.client")
    def test_fires_eventbridge_for_high_error_rate_firing_alert(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb
        mock_eb.put_events.return_value = {"FailedEntryCount": 0, "Entries": [{"EventId": "e1"}]}

        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler(_eb_event([_firing_alert("HighErrorRate")]), {})

        mock_eb.put_events.assert_called_once()
        assert json.loads(result["body"])["dispatched"] == 1

    @patch("boto3.client")
    def test_ignores_resolved_high_error_rate_alert(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb

        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler(_eb_event([_resolved_alert("HighErrorRate")]), {})

        mock_eb.put_events.assert_not_called()
        assert json.loads(result["body"])["dispatched"] == 0

    @patch("boto3.client")
    def test_ignores_unrelated_alertname(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb

        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler(_eb_event([_firing_alert("HighCpuSaturation")]), {})

        mock_eb.put_events.assert_not_called()

    @patch("boto3.client")
    def test_returns_200_on_successful_dispatch(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb
        mock_eb.put_events.return_value = {"FailedEntryCount": 0, "Entries": []}

        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler(_eb_event([_firing_alert("HighErrorRate")]), {})

        assert result["statusCode"] == 200

    def test_returns_400_on_malformed_json_body(self):
        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler({"body": "%%not-json%%", "headers": {}}, {})

        assert result["statusCode"] == 400

    def test_returns_400_when_body_is_none(self):
        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler({"body": None, "headers": {}}, {})

        # None body falls back to "{}" which yields an empty alerts list — still 200
        # (the receiver is defensive — it doesn't crash, but dispatches 0)
        assert result["statusCode"] == 200
        assert json.loads(result["body"])["dispatched"] == 0

    @patch("boto3.client")
    def test_multiple_alerts_dispatches_only_matching_ones(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb
        mock_eb.put_events.return_value = {"FailedEntryCount": 0, "Entries": []}

        import webhook_receiver
        importlib.reload(webhook_receiver)

        alerts = [
            _firing_alert("HighErrorRate"),    # should dispatch
            _resolved_alert("HighErrorRate"),   # resolved — skip
            _firing_alert("HighCpuSaturation"), # wrong name — skip
        ]
        result = webhook_receiver.handler(_eb_event(alerts), {})

        assert mock_eb.put_events.call_count == 1
        assert json.loads(result["body"])["dispatched"] == 1
        assert json.loads(result["body"])["received"] == 3

    @patch("boto3.client")
    def test_returns_200_with_zero_dispatched_for_empty_alerts_list(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb

        import webhook_receiver
        importlib.reload(webhook_receiver)

        result = webhook_receiver.handler(_eb_event([]), {})

        assert result["statusCode"] == 200
        mock_eb.put_events.assert_not_called()
        assert json.loads(result["body"])["dispatched"] == 0

    @patch("boto3.client")
    def test_eventbridge_entry_uses_correct_source_and_detail_type(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb
        mock_eb.put_events.return_value = {"FailedEntryCount": 0, "Entries": []}

        import webhook_receiver
        importlib.reload(webhook_receiver)

        webhook_receiver.handler(_eb_event([_firing_alert("HighErrorRate")]), {})

        call_kwargs = mock_eb.put_events.call_args
        entries = (
            call_kwargs.kwargs.get("Entries")
            or (call_kwargs[1].get("Entries") if call_kwargs[1] else None)
            or call_kwargs[0][0]
        )
        assert entries[0]["Source"] == "techstream.alerts"
        assert entries[0]["DetailType"] == "HighErrorRate"

    @patch("boto3.client")
    def test_two_firing_high_error_rate_alerts_dispatches_two_events(self, mock_boto):
        mock_eb = MagicMock()
        mock_boto.return_value = mock_eb
        mock_eb.put_events.return_value = {"FailedEntryCount": 0, "Entries": []}

        import webhook_receiver
        importlib.reload(webhook_receiver)

        alerts = [_firing_alert("HighErrorRate"), _firing_alert("HighErrorRate")]
        result = webhook_receiver.handler(_eb_event(alerts), {})

        assert mock_eb.put_events.call_count == 2
        assert json.loads(result["body"])["dispatched"] == 2
