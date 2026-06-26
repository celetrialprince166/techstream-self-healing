# Outputs are added per phase as modules are wired in. Expected shape:
#
# output "app_url"        { value = module.alb.dns_name }            # Phase 1
# output "asg_name"       { value = module.compute.asg_name }        # Phase 1 (remediation target)
# output "grafana_url"    { value = module.monitoring.grafana_url }  # Phase 2
# output "remediation_fn" { value = module.lambda.function_arn }     # Phase 4
# output "eventbridge_rule" { value = module.eventbridge.rule_name } # Phase 4
