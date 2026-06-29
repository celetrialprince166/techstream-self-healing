output "sns_topic_arn" {
  description = "ARN of the SNS topic that receives DevOps Guru insight notifications."
  value       = aws_sns_topic.devops_guru.arn
}

output "resource_collection_id" {
  description = "ID of the DevOps Guru resource collection (tag-scoped)."
  value       = aws_devopsguru_resource_collection.techstream.id
}
