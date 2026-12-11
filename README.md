# FleetPulse

A GPS fleet-telemetry platform that **watches itself**. It pages a human when trucks go silent and
**automatically aborts** a release that makes telemetry stale.

### Data and alert flow

```mermaid
flowchart LR
  SIM["simulator<br/>50 trucks"] -->|"HTTP batch"| RCV["receiver<br/>stamps recv_ts"]
  RCV -->|"produce gps.raw<br/>12 partitions"| RP[("Redpanda<br/>Kafka API")]
  RP --> PROC["processor x4<br/>Argo Rollout"]
  PROC --> VK[("Valkey<br/>last position")]
  VK --> MAP["fleet-map<br/>live map"]
  RCV -. metrics .-> PROM["Prometheus"]
  PROC -. metrics .-> PROM
  MAP -. metrics .-> PROM
  PROM --> GRAF["Grafana"]
  PROM --> AM["Alertmanager"]
  AM --> TG["Telegram"]
  AM --> EM["Email"]
```

### Delivery flow: canary with automatic abort

```mermaid
flowchart LR
  DEV["git push main"] --> CI["GitHub Actions<br/>lint, tests, Trivy gate"]
  CI -->|"OIDC, no static keys"| ECR["Amazon ECR"]
  ECR --> BUMP["image tag bump<br/>in gitops/"]
  BUMP --> ARGO["Argo CD<br/>k3s on EC2"]
  ARGO --> C25["canary 25%"]
  C25 --> AN{"analysis<br/>fleet-canary-health"}
  AN -->|"pass"| FULL["50% then 100%<br/>promoted"]
  AN -->|"fail: e2e p95"| ABORT["auto-abort<br/>stable keeps serving"]
  ABORT --> ALERT["RolloutAborted<br/>Telegram + email"]
  ABORT --> RESET["demo-reset:<br/>git revert"]
```

### CI/CD pipeline in plain words

I only run `git push`. Everything after that is automatic
([ci.yml](.github/workflows/ci.yml), [release.yml](.github/workflows/release.yml)).

```mermaid
flowchart TD
  A(["1. I change the app code and git push"]) --> B["2. Robots test everything at the same time"]
  B --> C{"3. All tests pass and no serious security holes?"}
  C -->|"no"| X["Stop: bad code is never released"]
  C -->|"yes"| D["4. Robot logs in to AWS with a temporary pass (OIDC)"]
  D --> E["5. Pack each of the 4 services into a container image"]
  E --> F{"6. Scan the images for security holes"}
  F -->|"found"| X
  F -->|"clean"| G["7. Store the images in Amazon ECR"]
  G --> H["8. Robot writes the new version number into Git"]
  H --> I(["9. The cluster sees the new version and updates itself"])
```

1. **Push.** I change code for one of the 4 services and run `git push`.
2. **Test.** GitHub Actions runs 5 checks side by side: lint, unit tests, Trivy scan, Terraform checks, Kubernetes manifest checks.
3. **Gate.** A failed check, or a CRITICAL fixable CVE, stops the pipeline.
4. **Log in.** GitHub OIDC gets a short-lived AWS role session. No AWS keys are stored in GitHub.
5. **Package.** Each service becomes a Docker image tagged with the commit, like `sha-1a2b3c4`.
6. **Scan again.** Trivy scans the built images. CRITICAL stops the release.
7. **Store.** Images go to Amazon ECR.
8. **Bump.** A bot commits the new image tags to `gitops/`.
9. **Sync.** Argo CD sees the commit and rolls it out. Undo is one `git revert`.

**Shows:** CI/CD · DevSecOps gate (Trivy, fails on CRITICAL) · Docker · Kubernetes · GitOps (Argo CD)
· progressive delivery (Argo Rollouts) · Prometheus/Grafana · SLO burn-rate alerting · runbooks · Terraform
· zero inbound ports (SSM) · no static keys (OIDC) · cost control.

| | |
|---|---|
| Build plan | [docs/BUILD_PLAN.md](docs/BUILD_PLAN.md) |
| Progress | [docs/STATUS.md](docs/STATUS.md) |
| Demo script and Q&A | [docs/DEMO.md](docs/DEMO.md) |
| Run manual (one session, start to teardown) | [docs/RUN_MANUAL.md](docs/RUN_MANUAL.md) |
| Interview demo guide (what to run, what to say) | [docs/INTERVIEW_DEMO.md](docs/INTERVIEW_DEMO.md) |

Runs on a single disposable EC2 instance (`m7i-flex.large`, 8 GB) created and destroyed with Terraform. Hourly price: see [docs/DEMO.md](docs/DEMO.md#cost) (to be verified).

## Status (2026-12-05)

| Area | State |
|---|---|
| k3s cluster, GitOps, fleet workloads | Done |
| Canary with automatic abort | Done: bad release aborted on `e2e-p95`, stable kept serving |
| Telegram alerts | Done: firing and resolved messages received on the phone |
| CI/CD (`ci`, `release`) | Done, except the gate-proof branch |
| Readable alerts + email + drill console | Done: live test 2026-12-05, Telegram + email, 0 send failures |
| Demo UIs | No login: Argo CD read-only, Grafana Viewer (local port-forward only) |
| Demo rehearsals | 1 of 3 passed; rehearsal 2 partial (both cases ran live) |
| DynamoDB, EKS overlay | Not started (optional) |

The environment is **down** between sessions. Details and evidence: [docs/STATUS.md](docs/STATUS.md).

## Repo map
| Path | What |
|---|---|
| `apps/` | 4 Python services: simulator, receiver, processor (Argo Rollout), fleet-map |
| `infra/` | Terraform: `bootstrap` (state bucket), `global` (ECR, GitHub OIDC role, budget), `envs/k3s` (VPC, node, SSM) |
| `gitops/` | Argo CD app-of-apps: platform (kube-prometheus-stack, Argo Rollouts), data (Redpanda, Valkey), fleet |
| `.github/workflows/` | `ci.yml` (lint, tests, Trivy gate, terraform validate, kubeconform), `release.yml` (OIDC → ECR → tag bump) |
| `scripts/` | PowerShell operator scripts: `up`, `down`, `ui`, `drill` (local drill console), `demo-*`, `cost-check` |
| `docs/runbooks/` | One runbook per alert |

## Run it (Windows, PowerShell 5.1)
```powershell
Copy-Item .env.example .env   # once; fill in Telegram + Gmail values (.env is gitignored)
scripts/up.ps1          # terraform apply (or start the stopped node), tunnel, Argo CD, alert routing; ~6-10 min
scripts/ui.ps1          # Argo CD :8081, Grafana :3000, Rollouts :3100, fleet map :8080
scripts/drill.ps1       # drill console on http://localhost:8090: buttons for every step below + test alert
scripts/demo-release.ps1 -Bad      # canary fails analysis -> auto-abort -> Telegram
scripts/demo-reset.ps1             # git revert -> Healthy
scripts/down.ps1        # terraform destroy + cost-check (prints nothing when clean)
```
A dead-man switch stops the node after 4 h even if `down.ps1` is forgotten.
