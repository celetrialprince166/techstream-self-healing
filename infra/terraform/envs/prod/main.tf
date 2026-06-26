locals {
  name_prefix = "${var.project}-${var.environment}" # techstream-prod
}

# ===========================================================================
# Phase 1 — Foundation: network + the app on EC2/ASG behind an ALB
# ===========================================================================
# The carried `network` module is private-only (from the prior lab). For this
# lab the ALB needs PUBLIC subnets + an Internet Gateway — adapt the module to
# take public_subnet_cidrs + app_subnet_cidrs and create the IGW/route, then
# uncomment this block.
#
# module "network" {
#   source              = "../../modules/network"
#   name_prefix         = local.name_prefix
#   vpc_cidr            = var.vpc_cidr
#   azs                 = var.azs
#   public_subnet_cidrs = var.public_subnet_cidrs
#   app_subnet_cidrs    = var.app_subnet_cidrs
# }
#
# module "alb"     { source = "../../modules/alb" }      # public ALB → app target group
# module "compute" { source = "../../modules/compute" }  # launch template + ASG running the app

# ===========================================================================
# Phase 2 — Golden-Signal monitoring (Prometheus + Grafana + Alertmanager)
# ===========================================================================
# module "monitoring" { source = "../../modules/monitoring" }  # Prometheus/Grafana/Alertmanager + dashboards + Error-Rate>5% alert

# ===========================================================================
# Phase 4 — Self-healing (alert → EventBridge → Lambda/SSM → restart or scale)
# ===========================================================================
# module "lambda"      { source = "../../modules/lambda" }       # remediation function + least-priv role
# module "ssm"         { source = "../../modules/ssm" }          # Run Command document: restart the service
# module "eventbridge" { source = "../../modules/eventbridge" }  # rule: alert event → remediation target
# module "sns"         { source = "../../modules/sns" }          # optional: notify what the auto-fix did

# ===========================================================================
# Phase 5 — AI RCA (Amazon DevOps Guru, scoped to this stack)
# ===========================================================================
# module "devops_guru" { source = "../../modules/devops-guru" }  # enable + scope by tag; COST — confirm before apply
