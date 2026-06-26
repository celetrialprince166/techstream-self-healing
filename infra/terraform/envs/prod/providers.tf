# Single region for TechStream (us-east-1 by default; override via var.region).
# DevOps Guru, EventBridge, Lambda, SSM, and the ALB are all available here.
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project
      Env       = var.environment
      ManagedBy = "terraform"
    }
  }
}
