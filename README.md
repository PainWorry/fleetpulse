# FleetPulse

A GPS fleet-telemetry platform that **watches itself**. It pages a human when trucks go silent and
**automatically aborts** a release that makes telemetry stale.

```
Simulator (50 trucks) → receiver → Redpanda (Kafka API, 12 partitions) → processor ×4 → Valkey (last position) → live map
                                                        │ metrics
                     Prometheus ──► Grafana · Alertmanager → Telegram
                                └─► Argo Rollouts canary analysis → promote / auto-abort
git push → GitHub Actions (tests · Trivy gate · build) → Amazon ECR → gitops/ → Argo CD → k3s on EC2
```

**Shows:** CI/CD · DevSecOps gate (Trivy, fails on CRITICAL) · Docker · Kubernetes · GitOps (Argo CD)
· progressive delivery (Argo Rollouts) · Prometheus/Grafana · SLO burn-rate alerting · runbooks · Terraform
· zero inbound ports (SSM) · no static keys (OIDC) · cost control.

| | |
|---|---|
| Build plan | [docs/BUILD_PLAN.md](docs/BUILD_PLAN.md) |
| Progress | [docs/STATUS.md](docs/STATUS.md) |
| Demo script and Q&A | [docs/DEMO.md](docs/DEMO.md) |

Runs on a single disposable EC2 instance (`m7i-flex.large`, 8 GB) created and destroyed with Terraform. Hourly price: see [docs/DEMO.md](docs/DEMO.md#cost) (to be verified).

## Repo map
| Path | What |
|---|---|
| `apps/` | 4 Python services: simulator, receiver, processor (Argo Rollout), fleet-map |
| `infra/` | Terraform: `bootstrap` (state bucket), `global` (ECR, GitHub OIDC role, budget), `envs/k3s` (VPC, node, SSM) |
| `gitops/` | Argo CD app-of-apps: platform (kube-prometheus-stack, Argo Rollouts), data (Redpanda, Valkey), fleet |
| `.github/workflows/` | `ci.yml` (lint, tests, Trivy gate, terraform validate, kubeconform), `release.yml` (OIDC → ECR → tag bump) |
| `scripts/` | PowerShell operator scripts: `up`, `down`, `ui`, `demo-*`, `cost-check` |
| `docs/runbooks/` | One runbook per alert |

## Run it (Windows, PowerShell 5.1)
```powershell
$env:TELEGRAM_BOT_TOKEN = '<bot token>'; $env:TELEGRAM_CHAT_ID = '<chat id>'
scripts/up.ps1          # terraform apply (or start the stopped node), tunnel, Argo CD, alert routing; ~6-10 min
scripts/ui.ps1          # Argo CD :8081, Grafana :3000, Rollouts :3100, fleet map :8080
scripts/demo-release.ps1 -Bad      # canary fails analysis -> auto-abort -> Telegram
scripts/demo-reset.ps1             # git revert -> Healthy
scripts/down.ps1        # terraform destroy + cost-check (prints nothing when clean)
```
A dead-man switch stops the node after 4 h even if `down.ps1` is forgotten.
