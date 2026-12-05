# FleetPulse: interview demo guide

**One line:** a GPS fleet-telemetry platform that pages a human when trucks go silent, and **automatically aborts a release** that makes telemetry slow. Everything goes through Git.

Full setup: [RUN_MANUAL.md](RUN_MANUAL.md). Speaker Q&A: [DEMO.md](DEMO.md#qa-speaker-notes-build_plan-10). Evidence: [STATUS.md](STATUS.md).

## What it proves

| Skill | Where the interviewer sees it |
|:---|:---|
| CI/CD + DevSecOps | GitHub Actions `ci` (lint, tests, Trivy gate fails on CRITICAL) and `release` (OIDC → ECR → image tag bump). No static AWS keys |
| GitOps | Argo CD app-of-apps syncs every change from `main`. Releases and rollbacks are commits |
| Progressive delivery | Argo Rollouts canary 25% → 50% → 100%, gated by Prometheus analysis (`e2e-p95`) |
| Observability + alerting | Prometheus SLO burn-rate rules, Grafana dashboard, Alertmanager → **Telegram + email** with readable messages and runbook links |
| Infrastructure as code + cost control | Terraform VPC, k3s node, SSM. Zero inbound ports. 4 h dead-man switch. `down.ps1` destroys everything |

## Before the interview (T-15 min)

Every terminal starts in the repo root:
```powershell
Set-Location <path-to-your-fleetpulse-clone>
```

1. `git status` is clean (the push buttons need it). Release is at baseline: `.\scripts\demo-reset.ps1 -Baseline` if not.
2. Terminal A: `powershell -ExecutionPolicy Bypass -File .\scripts\up.ps1` (costs money, ~7 min; last run 06:33).
3. Terminal B: `powershell -ExecutionPolicy Bypass -File .\scripts\ui.ps1`. No login: Argo CD read-only, Grafana Viewer.
4. Terminal C: `powershell -ExecutionPolicy Bypass -File .\scripts\drill.ps1`. It opens the drill console in the browser.
5. Terminal D: `kubectl --kubeconfig $HOME\.kube\fleetpulse.yaml argo rollouts get rollout processor -n fleet -w`. This also keeps the SSM tunnel alive (it closes after ~20 min idle).
6. Press **Send test alert**. Telegram and email arrive. Phone screen-mirrored or on the desk.

Browser tabs, in this order: Argo CD `:8081` · Rollouts `:3100/rollouts/fleet` · Grafana `:3000/d/fleet-health` · Map `:8080` · GitHub Actions · Drill console `:8090`.

## Live demo (about 6 minutes)

| Time | Do (drill console button) | Show | Say |
|:---|:---|:---|:---|
| 0:00 | none | Map, Argo CD all Synced/Healthy | "50 trucks stream GPS. The whole platform is declared in Git and synced by Argo CD." |
| 0:30 | **Silence 5 trucks** | Map: 5 grey pins. Grafana "Silent vehicles" = 5 | "Trucks going silent is the business failure. Let's see who gets told." |
| ~1:30 | none | Phone: **one** grouped VehicleSilent message (Telegram + email) | "One grouped message, not five. It says impact, next step, and links the runbook." |
| 2:00 | **Restore trucks** | RESOLVED message | "Resolved notifications close the loop." |
| 2:15 | **Ship good release** (confirm) | GitHub commit → Argo CD sync → Rollouts 25% → analysis passes → 100%, `v1.1.0` | "A release is a commit. The canary is promoted only after Prometheus says p95 is fine." |
| 3:30 | **Ship bad release** (confirm) | Rollouts: canary 25%, AnalysisRun **Failed** on `e2e-p95`, **auto-abort**. Grafana p95 spike | "This build adds latency. Nobody pressed rollback: the analysis did. Stable pods never stopped serving." |
| ~4:30 | none | Phone: **RolloutAborted** | "And the on-call person knows why, with a link to the dashboard." |
| 4:45 | **Reset to last good** (confirm) | Git revert commit, Rollout Healthy | "Git stays the source of truth: the fix is a revert." |
| 5:15 | none | GitHub Actions: green `ci` + `release`; a Trivy-blocked run | "Images only reach ECR through OIDC after tests and a CVE gate." |
| 5:45 | none | Terminal | "Zero inbound ports, no static keys, destroyed after use. Here is `down.ps1`." |

Timing: a push needs ~1 min for Argo CD to sync, plus ~50 s for the bad canary to fail analysis. Talk while it runs.

## Capture for the portfolio (one run)

Save in `artifacts/screenshots/rehearsal2/` with `.\scripts\proof.ps1 -Shot <name> -Delay 5`. Phone shots by hand.

1. `04-argocd-synced`: all apps Synced/Healthy.
2. `13-canary-25` and `14-good-promoted`: canary steps, AnalysisRun Successful.
3. `16-bad-aborted`: AnalysisRun Failed on `e2e-p95`, rollout aborted.
4. `18-grafana-p95`: the p95 spike.
5. Phone: VehicleSilent, RolloutAborted, RESOLVED (Telegram) and one email.
6. `19-reset-healthy`, GitHub Actions run list, `21-no-instance` after `down.ps1`.

Before sharing: hide the bot token, email addresses, AWS account ID and the drill URL token.

## If something breaks live

| Symptom | Fix |
|:---|:---|
| "connection refused" everywhere | `.\scripts\tunnel.ps1`, then `.\scripts\ui.ps1` |
| Grafana / Argo CD "failed to fetch" | `.\scripts\ui.ps1` |
| Push button: `cannot pull with rebase` | Commit or stash local changes |
| No phone message after 2 min | Show Alertmanager: `kubectl -n monitoring port-forward svc/kps-alertmanager 9093` → http://localhost:9093 |
| AWS or Wi-Fi down | Play the backup recording and walk through the repo and the screenshots |

## After (always)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\down.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\ui.ps1 -Stop
powershell -ExecutionPolicy Bypass -File .\scripts\tunnel.ps1 -Stop
```
