locals {
  name_prefix = "${var.project}-${var.environment}" # techstream-prod
}

# ===========================================================================
# Phase 1 — Foundation: network + the app on EC2/ASG behind an ALB
# ===========================================================================

module "network" {
  source              = "../../modules/network"
  name_prefix         = local.name_prefix
  vpc_cidr            = var.vpc_cidr
  azs                 = var.azs
  public_subnet_cidrs = var.public_subnet_cidrs
  app_subnet_cidrs    = var.app_subnet_cidrs
}

# Note: compute is declared before alb because alb depends on compute.app_sg_id.
# Terraform resolves the dependency graph correctly regardless of declaration order,
# but declaring compute first makes the cross-module reference explicit.
module "compute" {
  source               = "../../modules/compute"
  name_prefix          = local.name_prefix
  vpc_id               = module.network.vpc_id
  app_subnet_ids       = module.network.app_subnet_ids
  alb_target_group_arn = module.alb.target_group_arn
  alb_sg_id            = module.alb.alb_sg_id
  instance_type        = var.instance_type
  vpc_cidr             = var.vpc_cidr
}

module "alb" {
  source            = "../../modules/alb"
  name_prefix       = local.name_prefix
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  app_sg_id         = module.compute.app_sg_id
}

# ===========================================================================
# Phase 2 — Golden-Signal monitoring (Prometheus + Grafana + Alertmanager)
# ===========================================================================
module "monitoring" {
  source                 = "../../modules/monitoring"
  name_prefix            = local.name_prefix
  vpc_id                 = module.network.vpc_id
  public_subnet_id       = module.network.public_subnet_ids[0]
  vpc_cidr               = module.network.vpc_cidr
  alb_dns                = module.alb.alb_dns_name
  grafana_admin_password = var.grafana_admin_password
  webhook_url            = module.remediation.webhook_url
  error_rate_threshold   = var.error_rate_threshold
}

# ===========================================================================
# Phase 4 — Self-healing (alert → EventBridge → Lambda/SSM → restart or scale)
# ===========================================================================
module "remediation" {
  source      = "../../modules/remediation"
  name_prefix = local.name_prefix
  region      = var.region
  asg_name    = module.compute.asg_name
}

# ===========================================================================
# Phase 5 — AI RCA (Amazon DevOps Guru, scoped to this stack)
# COST: ~$0.003/resource/hour — disable in teardown (terraform destroy)
# ===========================================================================
module "devops_guru" {
  source      = "../../modules/devops-guru"
  name_prefix = local.name_prefix
  tag_key     = "Project"
  tag_value   = "techstream"
}
