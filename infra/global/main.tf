# Account-wide resources shared by every environment: ECR repos, GitHub OIDC, CI role, budget.
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # init: terraform init -backend-config="bucket=<state_bucket from infra/bootstrap>"
  backend "s3" {
    key          = "global/terraform.tfstate"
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
    tags = { Project = "fleetpulse", Env = "global", ManagedBy = "terraform" }
  }
}

locals {
  services = ["simulator", "receiver", "processor", "fleet-map"]
}

data "aws_caller_identity" "current" {}

# ---------- ECR ----------
resource "aws_ecr_repository" "svc" {
  for_each             = toset(local.services)
  name                 = "fleetpulse/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true # demo account: destroy must not block on images

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "svc" {
  for_each   = aws_ecr_repository.svc
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "keep last 15 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 15 }
      action       = { type = "expire" }
    }]
  })
}

# ---------- GitHub OIDC ----------
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list is optional on recent AWS providers [verify]; AWS validates GitHub's cert chain itself.
}

locals {
  oidc_provider_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "ci_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # main branch only; no GitHub `environment:` in release.yml (it would change `sub`).
    # The repo uses GitHub immutable subject claims (oidc/customization/sub: use_immutable_subject=true),
    # so `sub` is repo:<owner>@<owner_id>/<name>@<repo_id>:ref:refs/heads/main, not repo:<owner>/<name>:...
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [var.ci_oidc_subject]
    }
  }
}

resource "aws_iam_role" "ci" {
  name                 = "fleetpulse-ci"
  assume_role_policy   = data.aws_iam_policy_document.ci_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "ci" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"] # cannot be resource-scoped
    resources = ["*"]
  }
  statement {
    sid = "EcrPushDescribe"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [for r in aws_ecr_repository.svc : r.arn]
  }
}

resource "aws_iam_role_policy" "ci" {
  name   = "ecr-push"
  role   = aws_iam_role.ci.id
  policy = data.aws_iam_policy_document.ci.json
}

# ---------- Budget ----------
resource "aws_budgets_budget" "monthly" {
  name         = "fleetpulse-monthly"
  budget_type  = "COST"
  limit_amount = "10"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.budget_email]
    }
  }
}
