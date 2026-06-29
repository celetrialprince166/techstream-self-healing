# ---------------------------------------------------------------------------
# TechStream ALB module — internet-facing Application Load Balancer.
#
# Architecture rationale:
#   - The ALB sits in the PUBLIC subnets so it is reachable from the internet.
#   - Its security group allows inbound HTTP (80) from 0.0.0.0/0 only.
#     HTTPS (443) is deferred to Phase 2 when an ACM certificate is attached.
#   - Egress from the ALB is scoped to the app SG on port 80 only (no
#     0.0.0.0/0 all-protocols egress — least-privilege).
#   - The app security group (owned by the compute module) only allows port 80
#     ingress FROM this ALB SG — never from 0.0.0.0/0.
#   - Health-check path /api/health/ matches the nginx stub served by the
#     launch-template user_data; unhealthy_threshold=3 gives the node ~90 s
#     before it is pulled from rotation.
#   - Target type is "instance" so the ASG can register/deregister EC2s
#     automatically via target_group_arns on the ASG resource.
# ---------------------------------------------------------------------------

# ---- ALB security group ----
resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-alb-sg"
  description = "ALB: allow inbound HTTP from internet; outbound to app instances"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name_prefix}-alb-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  description       = "HTTP from internet"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = var.app_sg_id
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
  description                  = "ALB to app instances on port 80 only"
}

# ---- Application Load Balancer ----
resource "aws_lb" "this" {
  name               = "${var.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  # Access logs can be enabled in Phase 2 (requires an S3 bucket with the
  # correct bucket policy). Leaving off for Phase 1 to avoid extra resources.
  enable_deletion_protection = false

  tags = { Name = "${var.name_prefix}-alb" }
}

# ---- Target group ----
resource "aws_lb_target_group" "app" {
  name        = "${var.name_prefix}-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    path                = "/api/health/"
    protocol            = "HTTP"
    interval            = 30
    healthy_threshold   = 2
    unhealthy_threshold = 3
    matcher             = "200"
  }

  tags = { Name = "${var.name_prefix}-tg" }
}

# ---- HTTP listener: port 80 → forward to app target group ----
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
