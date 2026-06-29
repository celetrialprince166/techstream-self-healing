data "aws_caller_identity" "current" {}

# ── EventBridge custom bus ────────────────────────────────────────────────────
# Using a custom bus keeps TechStream events isolated from the default bus and
# makes the EventBridge rule easier to scope — only our webhook receiver can
# put events here.
resource "aws_cloudwatch_event_bus" "techstream" {
  name = "${var.name_prefix}-alerts"
}

# ══════════════════════════════════════════════════════════════════════════════
# Webhook-receiver Lambda
#   • Receives Alertmanager POST webhooks via a public Function URL
#   • Filters for HighErrorRate firing → PutEvents onto the custom bus
#   • IAM is least-privilege: only events:PutEvents on this one bus
# ══════════════════════════════════════════════════════════════════════════════
data "archive_file" "webhook" {
  type        = "zip"
  source_file = "${path.module}/lambda/webhook_receiver.py"
  output_path = "${path.module}/lambda/webhook_receiver.zip"
}

resource "aws_cloudwatch_log_group" "webhook" {
  name              = "/aws/lambda/${var.name_prefix}-webhook-receiver"
  retention_in_days = 14
}

resource "aws_iam_role" "webhook" {
  name = "${var.name_prefix}-webhook-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "webhook" {
  name = "${var.name_prefix}-webhook-policy"
  role = aws_iam_role.webhook.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.webhook.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = "events:PutEvents"
        Resource = aws_cloudwatch_event_bus.techstream.arn
      }
    ]
  })
}

resource "aws_lambda_function" "webhook" {
  function_name    = "${var.name_prefix}-webhook-receiver"
  filename         = data.archive_file.webhook.output_path
  source_code_hash = data.archive_file.webhook.output_base64sha256
  role             = aws_iam_role.webhook.arn
  handler          = "webhook_receiver.handler"
  runtime          = "python3.12"
  timeout          = 10

  environment {
    variables = {
      EVENT_BUS_NAME            = aws_cloudwatch_event_bus.techstream.name
      ALERTMANAGER_SECRET_TOKEN = var.alertmanager_secret_token
    }
  }

  depends_on = [aws_cloudwatch_log_group.webhook]
}

# Public Function URL — Alertmanager can't sign AWS requests, so auth is NONE.
# The endpoint is obscure (random suffix) and accepts only POST; blast radius
# is limited to injecting events onto our private custom bus.
resource "aws_lambda_function_url" "webhook" {
  function_name      = aws_lambda_function.webhook.function_name
  authorization_type = "NONE"
}

# ══════════════════════════════════════════════════════════════════════════════
# Remediation Lambda
#   • Triggered by EventBridge rule (HighErrorRate event)
#   • Discovers InService instances from the ASG at runtime
#   • Sends SSM Run Command: restore nginx config backup, or restart nginx
#   • Idempotent: safe to fire repeatedly
#   • IAM: ssm:SendCommand scoped to techstream-tagged instances + one ASG
# ══════════════════════════════════════════════════════════════════════════════
data "archive_file" "remediation" {
  type        = "zip"
  source_file = "${path.module}/lambda/remediation.py"
  output_path = "${path.module}/lambda/remediation.zip"
}

resource "aws_cloudwatch_log_group" "remediation" {
  name              = "/aws/lambda/${var.name_prefix}-remediation"
  retention_in_days = 14
}

resource "aws_iam_role" "remediation" {
  name = "${var.name_prefix}-remediation-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "remediation" {
  name = "${var.name_prefix}-remediation-policy"
  role = aws_iam_role.remediation.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # CloudWatch Logs — scoped to this Lambda's log group only
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.remediation.arn}:*"
      },
      # SSM SendCommand — two separate statements because AWS evaluates the
      # ssm:resourceTag condition per-resource: AWS-managed documents have no
      # user tags so the condition would deny the document resource if combined.
      {
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = "arn:aws:ssm:${var.region}::document/AWS-RunShellScript"
      },
      {
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*"
        Condition = {
          StringEquals = {
            "ssm:resourceTag/Project" = "techstream"
          }
        }
      },
      # SSM GetCommandInvocation — for status polling (used in future phases)
      {
        Effect   = "Allow"
        Action   = "ssm:GetCommandInvocation"
        Resource = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:command/*"
      },
      # ASG Describe — required for instance discovery (no resource-level scope for Describe)
      {
        Effect   = "Allow"
        Action   = "autoscaling:DescribeAutoScalingGroups"
        Resource = "*"
      },
      # ASG scale-out — scoped to this one ASG (optional remediation action)
      {
        Effect  = "Allow"
        Action  = ["autoscaling:SetDesiredCapacity", "autoscaling:UpdateAutoScalingGroup"]
        Resource = "arn:aws:autoscaling:${var.region}:${data.aws_caller_identity.current.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.asg_name}"
      },
    ]
  })
}

resource "aws_lambda_function" "remediation" {
  function_name    = "${var.name_prefix}-remediation"
  filename         = data.archive_file.remediation.output_path
  source_code_hash = data.archive_file.remediation.output_base64sha256
  role             = aws_iam_role.remediation.arn
  handler          = "remediation.handler"
  runtime          = "python3.12"
  timeout          = 60

  environment {
    variables = {
      ASG_NAME = var.asg_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.remediation]
}

# Allow EventBridge to invoke the remediation Lambda
resource "aws_lambda_permission" "eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.remediation.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.high_error_rate.arn
}

# ── EventBridge rule — HighErrorRate ─────────────────────────────────────────
# Matches only events that our webhook receiver put on the custom bus with
# source=techstream.alerts and detail-type=HighErrorRate. Any other event
# (including resolved alerts) does not match.
resource "aws_cloudwatch_event_rule" "high_error_rate" {
  name           = "${var.name_prefix}-high-error-rate"
  description    = "Routes HighErrorRate firing alerts to the remediation Lambda"
  event_bus_name = aws_cloudwatch_event_bus.techstream.name

  event_pattern = jsonencode({
    source      = ["techstream.alerts"]
    detail-type = ["HighErrorRate"]
  })
}

resource "aws_cloudwatch_event_target" "remediation" {
  rule           = aws_cloudwatch_event_rule.high_error_rate.name
  event_bus_name = aws_cloudwatch_event_bus.techstream.name
  target_id      = "RemediationLambda"
  arn            = aws_lambda_function.remediation.arn
}
