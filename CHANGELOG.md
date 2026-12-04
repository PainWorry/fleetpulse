# Changelog

All notable changes to this showcase are recorded here. Newest first.

## 2026-12-04

### Fixed (cluster networking, found on first up.ps1 run)
- Root cause: VPC `10.42.0.0/16` overlapped k3s's default pod CIDR `10.42.0.0/16`. The VPC DNS resolver (`10.42.0.2`) was unreachable from pods, so CoreDNS could not resolve `github.com` (Argo CD root app: `ComparisonError`), and `metrics-server` timed out against `10.43.0.1:443`.
- Fix (local, not yet applied): `infra/envs/k3s/user_data.sh.tftpl` adds `--cluster-cidr=10.44.0.0/16`. VPC unchanged. user_data is in `ignore_changes`, so the node must be replaced: `terraform plan` shows 1 add / 1 destroy on `aws_instance.node` only.
- Tooling on the Windows host: AWS Session Manager plugin was already installed (not on this shell's PATH). `kubectl` and `helm` installed via winget.

### Trimmed for 8 GB
- `gitops/data/redpanda.yaml`: `--memory=1G` → `768M`; requests `cpu 500m, memory 1536Mi` → `cpu 250m, memory 1Gi`; limit `1536Mi` → `1Gi`.
- `gitops/platform/kps-values.yaml`: Prometheus requests `memory 1Gi` → `512Mi`; limit `2Gi` → `1Gi`.
- Unchanged on purpose: processor stays at 4 replicas (contract), app requests are already small.
- Offline check `scripts/check_manifests.py`: all 4 groups pass. Not yet tested on the cluster; Redpanda at 768M is the main risk.

### Added (node)
- `infra/envs/k3s`: EC2 node `i-000f69f0f14546b99` (`m7i-flex.large`, `fleetpulse-k3s`) created after your approval. Security group `sg-0490cfb9c3b22ddec` has no inbound rules. user_data (k3s install) runs on first boot; the kubeconfig SSM parameter is written by user_data, not Terraform. Cost while running ~ small; dead-man switch stops it after 4 h.

### Changed
- `infra/global`: CI role `fleetpulse-ci` trust now matches GitHub's immutable OIDC subject (`repo:PainWorry@101967620/fleetpulse@1482763118:ref:refs/heads/main`). Added variable `ci_oidc_subject`. Applied: 0 added, 1 changed, 0 destroyed.
- `infra/envs/k3s`: default `instance_type` changed from `t3.xlarge` to `m7i-flex.large` (8 GB, 2 vCPU). `t3.xlarge` is rejected on this account as not Free Tier eligible. Not applied yet.

### Fixed
- `release` workflow failed at AWS OIDC login (`Not authorized to perform sts:AssumeRoleWithWebIdentity`). Cause: repo uses immutable OIDC subject claims. Fixed by the trust change above; `release` re-run started.

### Added
- Repo `PainWorry/fleetpulse` (public), first commit `7699fc2`, pinned-versions commit `af350fd` on `main`.
- GitHub repo variables `AWS_CI_ROLE_ARN` and `ECR_REGISTRY`.
- AWS: state bucket, 4 ECR repos, budget alarm, CI role (applied via `infra/bootstrap` and `infra/global`).

### Known issues
- `m7i-flex.large` has half the RAM of the original `t3.xlarge` target. The full stack may not fit; resource requests and limits need trimming before `up.ps1`.
- The k3s `envs` apply and `up.ps1` have not run. Both cost money and need approval.
- None open for `release`: re-run passed (images in ECR, bump commit `8ac5191` on `origin/main`).

### Local, not yet committed
- `infra/global/main.tf`, `infra/global/variables.tf`, `infra/envs/k3s/variables.tf`, `docs/STATUS.md`, `CHANGELOG.md` are edited locally. `git pull` before the next commit; `origin/main` has the bump commit `8ac5191`.
