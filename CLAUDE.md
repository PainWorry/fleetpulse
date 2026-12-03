# FleetPulse: Agent Instructions

GPS fleet-telemetry DevOps showcase: canary + auto-rollback + SLO alerting on k3s/EC2.
Spec: `docs/BUILD_PLAN.md`. Progress: `docs/STATUS.md`.

## How to work
1. Read `docs/BUILD_PLAN.md` §1–§5 before touching code. §4 **Contracts** is fixed: names, ports, env vars, metrics, alerts.
2. Work **one phase at a time** (§6), in order. Don't build ahead.
3. Finish a phase only after its **Done when** checks pass. Paste the check output (or a summary) into `docs/STATUS.md`.
4. If a contract has to change, update §4 in BUILD_PLAN first, then every place that uses it.
5. Keep it small: add no components, services or tools that aren't in the plan.

## Ask the user first (never do these on your own)
- `terraform apply` / `terraform destroy`, `scripts/up.ps1` / `down.ps1`. **They cost money.**
- `git push`, creating the GitHub repo, changing repo visibility, setting GitHub secrets or variables.
  Scripts that push (`demo-release.ps1`, `demo-reset.ps1`) count as pushes: the user runs them, or you ask first.
- Creating any AWS or GitHub credentials, tokens or Telegram bots.

## Hard rules
- **AWS:** personal sandbox account only, profile `fleetpulse`, region `ap-southeast-1`. Never use an employer account.
- **No employer data:** no employer or customer names, account IDs, hostnames or internal resource names anywhere. Use generic telematics wording only.
- **No secrets in Git:** tokens come from env vars through `scripts/secrets.ps1`; tfvars with emails or IPs are gitignored.
- **No static AWS keys:** CI uses GitHub OIDC; the node uses its instance role.
- **Pin versions** (images, charts, actions, providers) and record them in `docs/STATUS.md` → *Pinned versions*. Never use `latest`.
- **Cost guard:** no NAT gateway, load balancer or EKS in the k3s stack. Every AWS resource is tagged `Project=fleetpulse`.
- **Zero inbound ports:** the security group stays empty for inbound traffic; use SSM.
- **[verify] items** in BUILD_PLAN: check them against the pinned version's docs, then record the result in STATUS.md → Verify log.

## Environment quirks
- Host is **Windows, PowerShell 5.1**: no `&&`, `||`, `?:` or `??`. Chain with `; if ($?) { ... }`.
- Operator scripts are `.ps1` in `scripts/`, and all of them dot-source `scripts/_common.ps1`. Bash is only used inside EC2 `user_data` and in-cluster Jobs.
- **File encoding:** in PS 5.1, `Out-File` and `>` write UTF-16 and `Set-Content -Encoding UTF8` adds a BOM, which breaks kubectl and kustomize. Always write files with
  `[IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))`.
- `_common.ps1` sets `[Net.ServicePointManager]::SecurityProtocol = 'Tls12'`, `$ErrorActionPreference = 'Stop'`, `$env:AWS_PROFILE = 'fleetpulse'`,
  and `$env:KUBECONFIG = "$HOME\.kube\fleetpulse.yaml"`, and defines `Invoke-Native` and `Test-Native`.
- Demo terminal: use **Windows Terminal**, not the old conhost; `kubectl argo rollouts get rollout -w` redraws with ANSI codes that conhost garbles.
- **Native commands don't stop on failure.** `$ErrorActionPreference='Stop'` ignores non-zero exit codes from terraform, git, kubectl, helm and aws.
  `_common.ps1` defines the two helpers below. Wrap every **one-shot** native call in `Invoke-Native`, e.g. `Invoke-Native { terraform -chdir=infra/envs/k3s apply -auto-approve }`.
  **Polling** (wait for a namespace, CRD, SSM agent, Healthy) uses `Test-Native`, because those commands exit 1 until the thing exists.
  **Every wait has a timeout** and prints a diagnostic when it expires:
  ```powershell
  function Invoke-Native([scriptblock]$Cmd) { & $Cmd; if ($LASTEXITCODE -ne 0) { throw "native command failed ($LASTEXITCODE): $Cmd" } }
  function Test-Native([scriptblock]$Cmd) { & $Cmd | Out-Null; return ($LASTEXITCODE -eq 0) }
  ```
- **Never use `2>&1` on native commands** while EAP is `Stop`: git, helm and terraform write normal progress to stderr, and PS 5.1 turns it into a terminating error.
  Script log lines go to `[Console]::Error.WriteLine(...)` or `Write-Host`.
- AWS CLI `--output text` may return several lines; join them with `-join "`n"`. Trim web responses: `(Invoke-RestMethod <url>).Trim()`.
- kubectl reaches the cluster only through the SSM tunnel (`scripts/tunnel.ps1`, `127.0.0.1:16443`). "Connection refused" means re-run the tunnel.
- Line endings: `*.sh`, `*.yaml`, `*.yml`, `*.tf`, `*.tftpl` must be **LF** (enforced by `.gitattributes`).
- Docker may not be installed locally. CI builds the images; local checks are `pytest`, `ruff`, `terraform validate`, `kubectl kustomize`.

## Verification commands (quick reference)
```powershell
python -m pytest apps/processor
ruff check apps
terraform -chdir=infra/envs/k3s validate
kubectl --kubeconfig $HOME\.kube\fleetpulse.yaml -n argocd get applications
kubectl argo rollouts get rollout processor -n fleet
```
