# Remote state in S3 with native lockfile locking (no DynamoDB). Bootstrap this bucket
# once with the AWS CLI before `terraform init` (see the provisioning-aws-infra skill),
# then set the bucket name below to match.
terraform {
  backend "s3" {
    bucket       = "techstream-tfstate-648637468459-use1"
    key          = "techstream/prod/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
