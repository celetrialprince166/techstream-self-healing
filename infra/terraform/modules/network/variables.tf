variable "name_prefix" {
  description = "Prefix for resource names (e.g. techstream-prod)."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
}

variable "azs" {
  description = "Availability zones — must have at least 2 for the ALB."
  type        = list(string)
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for the public subnets (ALB + NAT Gateway), one per AZ."
  type        = list(string)
}

variable "app_subnet_cidrs" {
  description = "CIDR blocks for the private app subnets (EC2/ASG), one per AZ."
  type        = list(string)
}
