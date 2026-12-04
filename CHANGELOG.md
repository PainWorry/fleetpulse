# Changelog

All notable changes to this showcase are recorded here. Newest first.

## 2026-12-04

### Rehearsal 1 (live, 11:55–12:01 local)
- Full DEMO.md run passed: VehicleSilent fire/resolve, good canary promoted, bad canary auto-aborted on `e2e-p95`, `RolloutAborted` fired, revert Healthy in 11 s, `down.ps1` clean. Evidence in `docs/STATUS.md` P7/P9.
- Telegram: Alertmanager sent 4 notifications, 0 failed; the user confirmed all 4 arrived on the phone. P7 done.

### Fixed (up.ps1 Telegram routing race)
- `up.ps1` waited only for the AlertmanagerConfig CRD to exist, then `secrets.ps1` applied 2 s after it became Established; the Secret was created but the AlertmanagerConfig was rejected (exit 1). `up.ps1` now waits until the kind can be listed; `secrets.ps1` retries the apply up to 6×; `Invoke-Native`/`Test-Native` reset `$LASTEXITCODE` so a missing executable reports the real error (`ab4a1ab`).

### Added (P9 demo kit, offline part)
- `docs/DEMO.md`: 5-minute script from BUILD_PLAN §7 with exact commands, expected screens, §10 interview Q&A, cost note, and the open list (3 live rehearsals, backup recording, Telegram check).
- `README.md`: links to the demo kit; price wording now points to the cost note instead of an unverified $/hr figure.
- Not done: live rehearsals (need `up.ps1`, costs money, needs approval) and the backup screen recording.

### Fixed (cluster networking, found on first up.ps1 run)
- Root cause: VPC `10.42.0.0/16` overlapped k3s's default pod CIDR `10.42.0.0/16`. The VPC DNS resolver (`10.42.0.2`) was unreachable from pods, so CoreDNS could not resolve `github.com` (Argo CD root app: `ComparisonError`), and `metrics-server` timed out against `10.43.0.1:443`.
- Fix (local, not yet applied): `infra/envs/k3s/user_data.sh.tftpl` adds `--cluster-cidr=10.44.0.0/16`. VPC unchanged. user_data is in `ignore_changes`, so the node must be replaced: `terraform plan` shows 1 add / 1 destroy on `aws_instance.node` only.
- Tooling on the Windows host: AWS Session Manager plugin was already installed (not on this shell's PATH). `kubectl` and `helm` installed via winget.

### Fixed (found in the stack check on the node)
- `topic-job.yaml`: rpk defaults the admin API to `localhost:9644`, so `rpk cluster health` looped forever inside the Job. Added `-X admin.hosts=redpanda.fleet.svc:9644`.
- `redpanda.yaml`: the `redpanda` Service exposed only 9092. Added the `admin` port 9644 (commit `482398b`).
- Argo CD: an old sync operation stayed stuck on a hook Job and blocked the fix. Cleared the operation (`operation: null`) and deleted the Job so it was recreated from the new revision.
- `prometheusrule.yaml`: `RolloutAborted` matched `rollout_info phase="Degraded"`. argo-rollouts 2.43.12 reports `phase="Abort"`. The rule now matches both (commit `6db7300`).
- `scripts/_common.ps1`: `Invoke-Native` and `Test-Native` turned native stderr (git progress) into a terminating error under `$ErrorActionPreference='Stop'`. Both now relax EAP around the call and still check the exit code (commit `3fd7c26`).

### Verified on the node (2026-12-04, ~08:30 local)
- All Argo CD apps Synced/Healthy: `argo-rollouts`, `data`, `fleet`, `kube-prometheus-stack`, `root`.
- `gps.raw` exists with 12 partitions (`rpk topic list`). 4 processor pods 1/1 Ready.
- Redpanda on the 8 GB node: 768M setting, about 160Mi used at the check.
- Demo: `demo-release.ps1 -Bad` (commit `4f72d7c`, `v1.2.0-bad`). AnalysisRun `processor-6469454c5-2-2` failed on `e2e-p95` (2 failures > limit 1). Rollout aborted, stable kept 4/4 available. `RolloutAborted` fired in Prometheus.
- Reset: `demo-reset.ps1` (`git revert`, commit `7415a09`). Rollout Healthy again.
- Not verified: the Telegram message on the phone. Alertmanager routes to the receiver with no send errors in its logs.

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
