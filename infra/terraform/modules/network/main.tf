# ---------------------------------------------------------------------------
# TechStream network module — public + private (app) subnets.
#
# Architecture rationale:
#   - Two PUBLIC subnets (one per AZ) host the ALB and the NAT Gateway.
#     map_public_ip_on_launch=true so any jump-box placed here gets a routable
#     IP; the ALB itself uses the subnet IDs, not the auto-assigned IPs.
#   - Two PRIVATE (app) subnets host the EC2/ASG instances. No public IPs;
#     outbound-only internet access flows through the single NAT Gateway.
#   - Single NAT Gateway (cost trade-off accepted for a lab — saves ~$32/mo
#     vs. two; add a second in az[1] for HA in production).
#   - Internet Gateway enables the ALB to be internet-facing and the NAT EIP
#     to reach the internet.
# ---------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.name_prefix}-vpc" }
}

# ---- Public subnets (ALB + NAT) ----
resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.name_prefix}-public-${var.azs[count.index]}"
    Tier = "public"
  }
}

# ---- Private app subnets (EC2/ASG) ----
resource "aws_subnet" "app" {
  count                   = length(var.app_subnet_cidrs)
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.app_subnet_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.name_prefix}-app-${var.azs[count.index]}"
    Tier = "private-app"
  }
}

# ---- Internet Gateway (required by the ALB + NAT EIP) ----
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-igw" }
}

# ---- Elastic IP for the NAT Gateway ----
resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${var.name_prefix}-nat-eip" }

  depends_on = [aws_internet_gateway.this]
}

# ---- NAT Gateway — placed in the first public subnet ----
# Single NAT: acceptable for a lab (saves ~$32/mo vs. two). For production HA,
# place one NAT per AZ and add a second private route table pointing to it.
resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = { Name = "${var.name_prefix}-nat" }

  depends_on = [aws_internet_gateway.this]
}

# ---- Public route table: default route → IGW ----
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-rt-public" }
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ---- Private route table: default route → NAT ----
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-rt-private" }
}

resource "aws_route" "private_default" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this.id
}

resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.app)
  subnet_id      = aws_subnet.app[count.index].id
  route_table_id = aws_route_table.private.id
}
