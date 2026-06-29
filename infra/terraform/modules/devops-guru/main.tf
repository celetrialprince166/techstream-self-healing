# DevOps Guru — scoped to resources tagged Project=techstream
#
# COST: ~$0.003/resource/hour billed by AWS. Disable in teardown.
# Scope is narrow (tag filter) so only TechStream resources are analyzed,
# not the whole AWS account.

resource "aws_devopsguru_resource_collection" "techstream" {
  type = "AWS_TAGS"

  tags {
    app_boundary_key = var.tag_key
    tag_values       = [var.tag_value]
  }
}

# SNS topic receives DevOps Guru insight notifications so insight events
# are visible outside the console for documentation purposes.
resource "aws_sns_topic" "devops_guru" {
  name = "${var.name_prefix}-devops-guru-insights"
}

resource "aws_devopsguru_notification_channel" "techstream" {
  sns {
    topic_arn = aws_sns_topic.devops_guru.arn
  }
}
