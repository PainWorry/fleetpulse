variable "region" {
  type    = string
  default = "ap-southeast-1"
}

variable "profile" {
  type    = string
  default = "fleetpulse"
}

variable "instance_type" {
  description = "Cheapest Free Tier eligible type with 8 GB RAM (t3.xlarge is rejected on this account). Stack resources are trimmed to fit."
  type        = string
  default     = "m7i-flex.large"
}

variable "use_spot" {
  description = "Persistent spot request with stop-on-interruption. Cheaper, but can be reclaimed mid-demo."
  type        = bool
  default     = false
}

variable "api_allowed_cidr" {
  description = "Fallback only: a /32 allowed to reach 6443 directly. null = no inbound rule (default)."
  type        = string
  default     = null
  validation {
    condition     = var.api_allowed_cidr == null || can(regex("/32$", var.api_allowed_cidr))
    error_message = "api_allowed_cidr must be a single /32."
  }
}

# Pinned versions. Record them in docs/STATUS.md -> Pinned versions.
variable "k3s_version" {
  description = "INSTALL_K3S_VERSION, e.g. v1.xx.y+k3s1 (pin an exact release)"
  type        = string
  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+\\+k3s[0-9]+$", var.k3s_version))
    error_message = "k3s_version must be an exact release like v1.33.4+k3s1."
  }
}

variable "ecr_cred_provider_version" {
  description = "cloud-provider-aws release for ecr-credential-provider, e.g. v1.xx.y"
  type        = string
}

variable "ecr_cred_provider_sha256" {
  description = "sha256 of the linux/amd64 ecr-credential-provider binary for that release"
  type        = string
  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.ecr_cred_provider_sha256))
    error_message = "ecr_cred_provider_sha256 must be 64 lowercase hex chars."
  }
}
