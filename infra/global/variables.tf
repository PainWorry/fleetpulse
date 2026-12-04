variable "region" {
  type    = string
  default = "ap-southeast-1"
}

variable "profile" {
  type    = string
  default = "fleetpulse"
}

variable "github_repo" {
  description = "owner/name of the GitHub repo allowed to assume the CI role, e.g. someone/fleetpulse"
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repo))
    error_message = "github_repo must look like owner/name."
  }
}

variable "ci_oidc_subject" {
  description = "Exact OIDC sub of the main-branch workflow run (immutable subject format). Read it with: gh api repos/<owner>/<name>/actions/oidc/customization/sub"
  type        = string
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com provider"
  type        = bool
  default     = true
}

variable "budget_email" {
  description = "Budget alert recipient. Keep it in an untracked *.tfvars file."
  type        = string
}
