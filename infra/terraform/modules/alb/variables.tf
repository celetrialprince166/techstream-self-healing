variable "name_prefix" {
  description = "Prefix for resource names (e.g. techstream-prod)."
  type        = string
}

variable "vpc_id" {
  description = "ID of the VPC to place the ALB in."
  type        = string
}

variable "public_subnet_ids" {
  description = "IDs of the public subnets where the ALB will be deployed (>= 2 AZs)."
  type        = list(string)
}

variable "app_sg_id" {
  description = "ID of the app instance security group (used to scope ALB egress to app instances)."
  type        = string
}
