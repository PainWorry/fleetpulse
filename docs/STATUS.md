# FleetPulse: Status

**Environment state:** ⬜ DOWN since 2026-12-04 12:01 local, after rehearsal 1 (`down.ps1`: 13 resources destroyed, no fleetpulse instance left; ECR images and state bucket remain). Cost Explorer month-to-date 2026-12-01..04: $0.00.

## Phases
| Phase | Status | Evidence / notes |
|---|---|---|
| P0 Workstation & accounts | 🟡 in progress | Have: git, gh, Terraform, AWS CLI, Python 3.13 (.venv). Missing: session-manager-plugin, kubectl, helm, kubectl-argo-rollouts, docker. AWS profile `fleetpulse` not created yet. Repo: public `PainWorry/fleetpulse` created 2026-12-04, first commit pushed; `OWNER` replaced in gitops repoURL/runbook_url. |
| P1 Applications | 🟡 in progress | 4 apps + tests: 17 passed (pytest per app); `ruff check apps scripts` clean. Remaining: `docker build` (no local Docker → CI) and base image digest pin. |
| P2 Terraform bootstrap & global | 🟡 applied (bootstrap + global) | Applied 2026-12-04: state bucket `fleetpulse-tfstate-2abea7`; ECR x4, budget, `fleetpulse-ci` role (`create_github_oidc_provider=false`: the account already had the GitHub OIDC provider). Repo variables set. 2026-12-04: CI role trust fixed for GitHub immutable OIDC subjects (`ci_oidc_subject`, applied, 1 changed). Remaining: `envs/k3s` apply (approval). |
| P3 CI/CD pipelines | 🟡 code written | `ci.yml` (lint + `check_manifests.py`, pytest ×4, Trivy fs, terraform, kustomize → kubeconform), `release.yml` (OIDC, skip-if-exists, build → Trivy → push, bump with 3× push retry). Actions pinned to commit SHAs. YAML parses. `ci` green on `af350fd` (run 47230369128). `release` green after the trust fix (run 47230369126 re-run): `sha-af350fd` in ECR, bump commit `8ac5191` on `origin/main`. Remaining: gate-proof branch. |
| P4 k3s cluster stack | ✅ | Node `i-0457828b82cb0bef0` (`m7i-flex.large`) up via `up.ps1` on 2026-12-04. Pod CIDR fixed (`--cluster-cidr=10.44.0.0/16`). Redpanda at 768M, Prometheus 512Mi request: all pods Running on the 8 GB node. Argo CD apps `argo-rollouts`, `data`, `fleet`, `kube-prometheus-stack`, `root` all Synced/Healthy at 08:20 local. |
| P5 GitOps bootstrap | ✅ | Root app + 4 children applied by `bootstrap`/`up.ps1`; Argo CD syncs from `origin/main`. Argo CD refresh of `data` needed a manual operation reset once (see CHANGELOG). |
| P6 Fleet workloads | ✅ | `gps.raw` created with 12 partitions, RF 1 (topics job after the admin-port fix). 4 processor pods 1/1 Ready, receiver 2/2, simulator, fleet-map, Valkey Running. |
| P7 Observability & alerting | ✅ | `RolloutAborted` verified firing in Prometheus during the bad release (`ALERTS` query, 08:24). Alertmanager routes to the `fleet-telegram` receiver (chat `978551182`) with no send errors in logs. Rehearsal 1 (2026-12-04 11:56–12:00): `alertmanager_notifications_total{integration="telegram"}` = 4 (VehicleSilent firing + resolved, RolloutAborted firing + resolved), every `alertmanager_notifications_failed_total{integration="telegram"}` = 0, so the Telegram API accepted all sends. **Phone receipt confirmed by the user (2026-12-04): all 4 messages arrived.** |
| P8 Progressive delivery | ✅ | Bad release `v1.2.0-bad` (commit `4f72d7c`): AnalysisRun `processor-6469454c5-2-2` failed on `e2e-p95` (2 failures > limit 1), Rollout aborted, stable kept serving (4/4 available). Reset via `git revert` (`7415a09`): Rollout Healthy. |
| P9 Demo kit & rehearsal | 🟡 1 of 3 rehearsals | `docs/DEMO.md` written (script, expected screens, Q&A, open list). README links it. **Rehearsal 1 ✅ (2026-12-04, 11:55–12:01):** baseline Healthy (no-op); silence 5 trucks → 5 VehicleSilent active at +43 s; good release `v1.1.0` (`af1568d`) promoted at +75 s, AnalysisRun `processor-76577bb8b8-2-2` Successful; restore → alerts resolved; bad release `v1.2.0-bad` (`e16456d`) auto-aborted at +42 s, AnalysisRun `processor-6469454c5-3-2` Failed on `e2e-p95` (2 > limit 1), `RolloutAborted` active at +64 s; `demo-reset` revert `da0b474` Healthy in 11 s; all 5 apps Synced/Healthy; `down.ps1` 13 destroyed. Found and fixed during it: up.ps1 applied Telegram routing before the AlertmanagerConfig kind was served (`ab4a1ab`). Not done: rehearsals 2 and 3, backup recording (user). |
| P10 DynamoDB (optional) | ⬜ todo | |
| P11 EKS overlay (later) | ⬜ todo | |

Legend: ⬜ todo · 🟡 in progress · ✅ done (Done-when checks passed) · ❌ blocked

## Pinned versions
| Component | Version | Pinned in |
|---|---|---|
| k3s | `v1.37.3+k3s1` (latest release, 2026-12-04) | infra/envs/k3s/k3s.tfvars |
| Argo CD chart | `10.20.4` (Argo CD app v3.x) | scripts/bootstrap.ps1 |
| Argo Rollouts chart | `2.43.12` | gitops/apps/argo-rollouts.yaml |
| kube-prometheus-stack chart | `94.4.1` | gitops/apps/kube-prometheus-stack.yaml |
| Redpanda image | `v26.2.2` (tag confirmed on registry 2026-12-04) | gitops/data/redpanda.yaml |
| Valkey image (8.x) | `8.1.12-alpine` | gitops/data/valkey.yaml |
| ecr-credential-provider (+ sha256) | `v1.37.0`, sha256 `842e0fd8…0681c` (matches the published .sha256) | infra/envs/k3s/k3s.tfvars |
| kubectl-argo-rollouts plugin | | workstation |
| Python base image | `python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016` (index digest, resolved 2026-12-04) | release.yml `BASE_IMAGE`, apps/*/Dockerfile |
| opentelemetry-api (transitive of fastapi) | `1.45.3`; 1.46.0 broke `fastapi` 0.165.1 tests in CI run 47393743648 (2026-12-05) | apps/*/requirements.txt |
| Terraform CLI | 1.16.6 | ci.yml + workstation |
| Terraform AWS provider | `~> 6.0` | infra/*/main.tf |
| actions/checkout | v7.0.1 `3d3c42e5aac5ba805825da76410c181273ba90b1` | .github/workflows/*.yml |
| actions/setup-python | v7.1.0 `6d4fd22b20465ccc0f7354476588e8df7c9ca0e0` | ci.yml |
| aws-actions/configure-aws-credentials | v6.3.2 `dc15517bef6b1d2dbba9c6871a971c61ecfbc08e` | release.yml |
| hashicorp/setup-terraform | v4.0.1 `dfe3c3f87815947d99a8997f908cb6525fc44e9e` | ci.yml |
| aquasecurity/trivy-action | v0.36.0 `ed142fd0673e97e23eac54620cfb913e5ce36c25` | .github/workflows/*.yml |
| kustomize (CI) | v5.8.3 | .github/workflows/*.yml |
| kubeconform (CI) | v0.8.0 | ci.yml |

SHAs were resolved with `git ls-remote` on 2026-12-04 (latest release tag of each repo). Review each action's release notes before the first run.

## Decisions log
| Date | Decision | Why |
|---|---|---|
| 2026-12-04 | Option B (k3s on one EC2) first, EKS later via overlay | Low cost (~$0.22/hr); same manifests |
| 2026-12-04 | Region ap-southeast-1, t3.xlarge | Close to Thailand; 16 GB RAM fits the full stack |
| 2026-12-04 | Redpanda instead of MSK; Valkey for last position | Kafka API in one pod; Valkey is BSD-licensed (Redis 7.4+ isn't) |
| 2026-12-04 | Telegram for alerts (Alertmanager native) | No relay needed |
| 2026-12-04 | kubectl through an SSM port-forward tunnel; zero inbound ports | Works on guest Wi-Fi, no IP allow-list, better security story |
| 2026-12-04 | SLO and canary measure `now - recv_ts` (receiver stamp), not device ts | Immune to clock skew and store-and-forward backfill |
| 2026-12-04 | Demo releases change env through `processor-release-patch.yaml`; reset = `git revert` | Reliable timing; revert returns to stable without a canary |
| 2026-12-04 | `fleet_vehicle_last_seen_timestamp_seconds` emitted by fleet-map from Valkey | Survives canary rollouts and pod restarts (review B1) |
| 2026-12-04 | Release patch is JSON6902; bad release `PROCESS_DELAY_MS=200` | Kustomize can't strategic-merge a CRD (B2); 200 ms fails analysis without tripping VehicleSilent (M3) |
| 2026-12-04 | Offline contract check `scripts/check_manifests.py` (PyYAML) runs in CI and locally | kubectl/kustomize not installed yet; catches JSON6902 duplicates, label/port/image drift, `<>&` in alert text |
| 2026-12-04 | CI Python 3.12 (matches runtime image), actions pinned by commit SHA | Tests run on the same minor version as prod; tags are mutable |
| 2026-12-04 | `release.yml` image job gated on `vars.AWS_CI_ROLE_ARN`/`ECR_REGISTRY` being set | Pushes before P2 is applied show the release as skipped, not failed |
| 2026-12-04 | GitHub repo is **public** | Portfolio piece for interviewers; no secrets or employer data in Git (enforced by CLAUDE.md hard rules) |
| 2026-12-04 | CI role trust uses the immutable OIDC subject (`repo:<owner>@<id>/<name>@<id>:ref:refs/heads/main`) | Repo has `use_immutable_subject=true`; the old `repo:<owner>/<name>` subject was rejected at AssumeRoleWithWebIdentity |
| 2026-12-04 | k3s node `m7i-flex.large` (8 GB) instead of `t3.xlarge` | `t3.xlarge` rejected as not Free Tier eligible on this account; cheapest Free Tier type with enough RAM. Stack must fit 8 GB |
| 2026-12-04 | Trim for 8 GB: Prometheus req 512Mi / limit 1Gi; Redpanda `--memory=768M`, req 1Gi / limit 1Gi | Sum of memory requests now ~4 GB of ~7.5 GB allocatable; contract unchanged (processor 4 replicas). Verified on the node: Redpanda ran at 160Mi under load |
| 2026-12-05 | Alert secrets from a gitignored repo-root `.env` (`Import-DotEnv` in `_common.ps1`, called by `up.ps1` and `secrets.ps1`); `.env.example` committed with empty values | User should not retype 5 secrets per session. Terminal vars still win; values never printed; file ACL limited to the user |
| 2026-12-05 | Demo UIs open without a login: Argo CD anonymous **read-only**, Grafana anonymous **Viewer**. Grafana admin from Secret `grafana-admin` (random, created once by `secrets.ps1`) | Demo time goes to CI/CD and alerting, not logins. Both UIs are reachable only through `kubectl port-forward` over the SSM tunnel (zero inbound ports); viewers cannot sync, delete or edit. Fixed admin secret also stops Grafana restarting on every git push |
| 2026-12-04 | Topics Job reaches Redpanda admin API (9644) through the Service | rpk defaults the admin API to localhost; the `redpanda` Service exposed only 9092, so the Job looped forever. Fixed in `topic-job.yaml` and `redpanda.yaml` |

## Cost log
| Date | Hours up | Est. cost | Notes |
|---|---|---|---|
| 2026-12-04 | ~1.5 h so far (07:51 to 08:30 local, one node) | not measured | Real cost is in Cost Explorer and the `fleetpulse-monthly` budget. Checked 2026-12-04: month-to-date about $0, budget `fleetpulse-monthly` limit $10, actual $0. |

## Review log
| Date | Reviewer | Verdict | Outcome |
|---|---|---|---|
| 2026-12-04 | staff-architect agent | NOT APPROVED (7 blockers, 11 major) | All findings applied in BUILD_PLAN v2 (rebalance stall, Redpanda advertise addr, topic auto-create race, Argo app health + retry, RolloutAborted labels, Telegram routing/noise, alert timing, canary math, reset semantics, `le="5.0"`, SSM tunnel, secrets in up.ps1, S4 wording, PS encoding, release pipeline jams, admission webhooks, user_data gaps, IAM scoping, cost guards). Re-review done (below). |
| 2026-12-04 | staff-architect agent (re-review v2) | NOT APPROVED (3 new blockers, 3 major, 9 minor) | 16 of 19 v1 items resolved; 3 partial. Blockers: B1 VehicleSilent gauge lives in processor pods → canary rollout drops series (move to fleet-map reading Valkey); B2 kustomize strategic-merge on Rollout replaces containers list (use JSON6902 patch); B3 kps webhooks off needs `prometheusOperator.tls.enabled: false`. Major: M1 PS 5.1 native exit codes (`Invoke-Native`), M2 `set -x` leaks kubeconfig in user_data, M3 bad canary lag also trips VehicleSilent. **All blockers, majors and minors applied in BUILD_PLAN v3** (+ CLAUDE.md `Invoke-Native`, no `2>&1`, Windows Terminal). Ready to build. |
| 2026-12-04 | staff-architect agent (loop 1 on v3) | APPROVED WITH CHANGES (0 blockers, 3 major, 13 minor) | N1 AMI drift would replace the live node → `ignore_changes = [ami, user_data]` + up.ps1 applies only when no instance exists. N2 dead-man not re-armed on a running node → up.ps1 always re-arms and prints the deadline. N3 `Invoke-Native` throws in polling loops → `Test-Native` + timeouts on every wait. Minors m-a..m-m applied (processor `/readyz` probe period 2 s, partition-spread check, no `"` in `python -c`, `--query Parameter.Value`, `snap wait` + `/snap/bin/aws`, node-Ready loop, demo-release no-op guard + push retry, ui.ps1 map forward, kps wave -1, P10 hop limit 2, spot persistent/stop, `kubectl kustomize`, collector `describe()` + test, tunnel TCP check). |
| 2026-12-04 | staff-architect agent (loop 2, N1–N3 diff) | **APPROVED** | N1–N3 and all 13 minors resolved; no new blockers or majors. 5 optional minors also applied: transitional instance states, re-arm verified via `get-command-invocation` + node-reported deadline, console-output fallback, poll `Parameter.Version` > 1, §9 row on `ignore_changes = [user_data]`. |

## Verify log
Items tagged [verify] in BUILD_PLAN. Record the result here while building.
| Item | Section | Result |
|---|---|---|
| `rollout_info` phase `Degraded` on abort + `exported_namespace` label | §4.6 | **Wrong on argo-rollouts 2.43.12.** Aborted canary reports `phase="Abort"`; label `exported_namespace` confirmed. Rule changed to `phase=~"Abort\|Degraded"` (commit `6db7300`); RolloutAborted fires. |
| `isNaN()` available in Rollouts successCondition | §4.9 | |
| Grafana default datasource uid = `prometheus` | §4.10 | |
| GitHub OIDC `thumbprint_list` optional in pinned AWS provider | P2 | |
| Trivy flags PyYAML 5.3.1 as CRITICAL | P3 | |
| ecr-credential-provider download URL | P4 | |
| kps chart: `prometheusOperator.tls.enabled: false` needed with webhooks off | §4.10 | |
| kustomize `images` transformer rewrites the Rollout's container image | §4.8 / P6 | |
| Alertmanager `telegramConfigs.message`, `parseMode`, `emailConfigs.html`/`headers`/`authPassword` in the pinned CRD | §4.7 | **OK (2026-12-05, live).** `kubectl apply` accepted; `amtool config routes test` → `telegram,email` for `team=fleetpulse`. |
| Alertmanager template `| html`, `index .Alerts 0`, `.StartsAt.Format` render | §4.7 | **OK (2026-12-05, live).** `alertmanager_notifications_total` telegram 5 / email 5, every `notifications_failed_total` reason 0 (incl. `templateError`). |
| Local drill console binds `http://localhost:8090` without admin | §4.7a | **OK (2026-12-04).** Non-admin `HttpListener` on `http://localhost:8090/` starts and serves. |
| Alertmanager service name `kps-alertmanager`, port 9093 (used by the test alert) | §4.7a | **OK (2026-12-05, live).** Drill console log `ok: Alertmanager port-forward`. |
| kps 94.4.1 Grafana: `admin.existingSecret` removes the random password from `checksum/secret` | §4.10 | **OK (2026-12-05).** `helm template` twice: default → two different checksums; with `existingSecret` → no `checksum/secret` annotation. Live cluster had 5 Grafana ReplicaSets in one session, one per Argo CD sync. |
| argo-cd 10.20.4: `configs.cm.users.anonymous.enabled` + `configs.rbac.policy.default: role:readonly` | P5 | **OK (2026-12-05, live).** Anonymous `GET /api/v1/applications` returns all apps; anonymous `POST .../fleet/sync` → 403. |

## Build log: alerts and drill console (local checks, no cost)
- BUILD_PLAN §4.6, §4.7, §4.7a updated. Two-child route recorded (a single `continue` route would drop the email child).
- `gitops/platform/alert-message.tmpl` added. Annotations `impact`, `dashboard_url`, `next_step` added to all four rules; VehicleSilent summary no longer names one truck.
- `scripts/secrets.ps1`: reads 5 env vars, validates formats, embeds the template, adds Secret `alert-email` and email receiver.
- `scripts/up.ps1`: fails fast on the 5 env vars.
- `scripts/drill.ps1`: new. Localhost:8090, token, confirm on push actions, one action at a time, test alert via port-forward to Alertmanager.
- Local checks: PowerShell parse OK for the 3 scripts; ASCII only; `kubectl kustomize gitops/fleet/base` OK; `check_manifests.py` all ok; `pytest` processor 5 passed, fleet-map 5 passed; `ruff check apps` passed.
- Not done: `kubectl kustomize` of the template is not applicable (embedded by script).
- Drill console HTTP test, cluster down (2026-12-04): 2 bugs found and fixed in `drill.ps1`.
  - Crash at start: `"$prefix?t=$token"` reads as variable `prefix?t` (StrictMode error). Now `"${prefix}?t=$token"`.
  - Push guard returned 500 when `confirmed` was missing (StrictMode on a missing property). Now 400; the push never ran in either case.
  - Added `-NoBrowser` for headless tests.
  - Results: page without token 403, with token 200; `/api/status` without token 403, with token 200 and `clusterReachable=false` (no crash); unknown path 404; `bad` unconfirmed, `reset` with `confirmed:false`, unknown action: all 400. Parse OK, ASCII only.
- Step 6 (live test: `up.ps1`, test alert, both cases, screenshots) waits for the user's go. It costs money.

## Live test 2026-12-05 (rehearsal 2, partial)
- `up.ps1` from cold: 13 resources created, all 5 Argo CD apps Synced/Healthy, **environment up in 06:33**. `.env` loaded (names only).
- Case 1: `Silence 5 trucks` silenced TRK-013/019/020/033/036; `Restore` OK.
- Case 2: bad release `fd668f8` → AnalysisRun Failed: `"e2e-p95" assessed Failed due to failed (2) > failureLimit (1)` → rollout `Degraded`, abort=true → `RolloutAborted` active at 11:36:27 UTC, routed to `telegram,email`, 0 send failures. Reset (`7c00034`) OK.
- Issues found and fixed:
  - SSM tunnel closed after ~20 min idle (`up.ps1` done 17:57, drill 18:19) → `tunnel.ps1` re-opens it. Keep a rollout watch running to hold traffic on the tunnel.
  - Drill console showed "Failed" for successful actions: PS 5.1 `Start-Process -PassThru` returns `ExitCode=$null` unless `.Handle` is read at start. Fixed in `drill.ps1`; checked (`ExitCode` empty before, `0` after).
  - `demo-release.ps1` refused to run with uncommitted tracked files (`git pull --rebase`). Commit local work before the demo.
  - Grafana restarted on every git push (random admin password → new `checksum/secret`), killing the port-forward and the login. Fixed with `grafana-admin` secret + anonymous Viewer (see Decisions, Verify log).
  - Argo CD login removed: anonymous read-only, applied live with `bootstrap.ps1` (helm revision 2).
