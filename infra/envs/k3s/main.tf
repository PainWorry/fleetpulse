# Single-node k3s on EC2. Zero inbound ports; kubectl via an SSM port-forward tunnel.
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # init: terraform init -backend-config="bucket=<state_bucket from infra/bootstrap>"
  backend "s3" {
    key          = "envs/k3s/terraform.tfstate"
    region       = "ap-southeast-1"
    profile      = "fleetpulse"
    use_lockfile = true
    encrypt      = true
  }
}

provider "aws" {
  region  = var.region
  profile = var.profile
  default_tags {
    tags = local.tags
  }
}

locals {
  tags       = { Project = "fleetpulse", Env = "k3s", ManagedBy = "terraform" }
  param_name = "/fleetpulse/k3s/kubeconfig"
  services   = ["simulator", "receiver", "processor", "fleet-map"]
}

data "aws_caller_identity" "current" {}
data "aws_availability_zones" "az" {
  state = "available"
}

# ---------- Network: one public subnet, no NAT ----------
resource "aws_vpc" "this" {
  cidr_block           = "10.42.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "fleetpulse-k3s" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = "10.42.1.0/24"
  availability_zone = data.aws_availability_zones.az.names[0]
  tags              = { Name = "fleetpulse-k3s-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# ---------- Security group: NO inbound ----------
resource "aws_security_group" "node" {
  name        = "fleetpulse-k3s-node"
  description = "k3s node: no inbound, all outbound (access via SSM)"
  vpc_id      = aws_vpc.this.id
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.node.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# Fallback only (default null = no rule). Prefer the SSM tunnel.
resource "aws_vpc_security_group_ingress_rule" "api_fallback" {
  count             = var.api_allowed_cidr == null ? 0 : 1
  security_group_id = aws_security_group.node.id
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
  cidr_ipv4         = var.api_allowed_cidr
}

# ---------- IAM instance role ----------
data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "fleetpulse-k3s-node"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "node" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "EcrPull"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [for s in local.services : "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/fleetpulse/${s}"]
  }
  statement {
    sid       = "KubeconfigUpload"
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.kubeconfig.arn]
  }
}

resource "aws_iam_role_policy" "node" {
  name   = "fleetpulse-node"
  role   = aws_iam_role.node.id
  policy = data.aws_iam_policy_document.node.json
}

resource "aws_iam_instance_profile" "node" {
  name = "fleetpulse-k3s-node"
  role = aws_iam_role.node.name
}

# ---------- Kubeconfig parameter (written by the node) ----------
resource "aws_ssm_parameter" "kubeconfig" {
  name  = local.param_name
  type  = "SecureString"
  tier  = "Intelligent-Tiering"
  value = "placeholder"
  lifecycle {
    ignore_changes = [value]
  }
}

# ---------- EC2 ----------
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_instance" "node" {
  ami                                  = data.aws_ssm_parameter.ubuntu_ami.value
  instance_type                        = var.instance_type
  subnet_id                            = aws_subnet.public.id
  vpc_security_group_ids               = [aws_security_group.node.id]
  iam_instance_profile                 = aws_iam_instance_profile.node.name
  associate_public_ip_address          = true
  instance_initiated_shutdown_behavior = "stop"

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    region                    = var.region
    param_name                = local.param_name
    k3s_version               = var.k3s_version
    ecr_cred_provider_version = var.ecr_cred_provider_version
    ecr_cred_provider_sha256  = var.ecr_cred_provider_sha256
  })

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 40
    encrypted   = true
    tags        = merge(local.tags, { Name = "fleetpulse-k3s-root" })
  }

  dynamic "instance_market_options" {
    for_each = var.use_spot ? [1] : []
    content {
      market_type = "spot"
      spot_options {
        # persistent + stop, otherwise a stopped spot instance can't be started again.
        spot_instance_type             = "persistent"
        instance_interruption_behavior = "stop"
      }
    }
  }

  tags = { Name = "fleetpulse-k3s" }

  # The AMI parameter moves often; a re-apply must never replace the live node (review N1).
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  depends_on = [aws_ssm_parameter.kubeconfig, aws_iam_role_policy.node, aws_route_table_association.public]
}
