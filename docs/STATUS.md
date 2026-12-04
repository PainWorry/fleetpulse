# FleetPulse: Status

**Environment state:** ⬜ DOWN  (update to 🟢 UP with the time whenever `up.ps1` runs; back to DOWN after `down.ps1`)

## Phases
| Phase | Status | Evidence / notes |
|---|---|---|
| P0 Workstation & accounts | 🟡 in progress | Have: git, gh, Terraform, AWS CLI, Python 3.13 (.venv). Missing: session-manager-plugin, kubectl, helm, kubectl-argo-rollouts, docker. AWS profile `fleetpulse` not created yet. Repo: public `PainWorry/fleetpulse` created 2026-12-04, first commit pushed; `OWNER` replaced in gitops repoURL/runbook_url. |
| P1 Applications | 🟡 in progress | 4 apps + tests: 17 passed (pytest per app); `ruff check apps scripts` clean. Remaining: `docker build` (no local Docker → CI) and base image digest pin. |
| P2 Terraform bootstrap & global | 🟡 applied (bootstrap + global) | Applied 2026-12-04: state bucket `fleetpulse-tfstate-2abea7`; ECR x4, budget, `fleetpulse-ci` role (`create_github_oidc_provider=false`: the account already had the GitHub OIDC provider). Repo variables set. 2026-12-04: CI role trust fixed for GitHub immutable OIDC subjects (`ci_oidc_subject`, applied, 1 changed). Remaining: `envs/k3s` apply (approval). |
| P3 CI/CD pipelines | 🟡 code written | `ci.yml` (lint + `check_manifests.py`, pytest ×4, Trivy fs, terraform, kustomize → kubeconform), `release.yml` (OIDC, skip-if-exists, build → Trivy → push, bump with 3× push retry). Actions pinned to commit SHAs. YAML parses. `ci` green on `af350fd` (run 47230369128). `release` green after the trust fix (run 47230369126 re-run): `sha-af350fd` in ECR, bump commit `8ac5191` on `origin/main`. Remaining: gate-proof branch. |
| P4 k3s cluster stack | 🟡 code written | Terraform + user_data + all `scripts/*.ps1` (PS 5.1 parser: 0 errors; `_common.ps1` helpers smoke-tested offline). Instance type `m7i-flex.large` (t3.xlarge rejected on this account). Remaining: trim stack to 8 GB; ⚠️ `envs/k3s` apply and `up.ps1` (approval). |
| P5 GitOps bootstrap | 🟡 code written | root app + 4 children (waves −1/0/1/2), platform values. `bootstrap.ps1` refuses to run while `PIN-ME`/`OWNER` remain. |
| P6 Fleet workloads | 🟡 code written | `scripts/check_manifests.py` passes: JSON6902 render gives each release var exactly once, labels/ports/probes/limits, image names match `images:`. `kubectl kustomize` not run yet (kubectl missing). |
| P7 Observability & alerting | 🟡 code written | PrometheusRule, dashboard JSON (9 panels), `secrets.ps1`, 4 runbooks in `docs/runbooks/`. |
| P8 Progressive delivery | 🟡 code written | AnalysisTemplate + `demo-silence/release/reset.ps1`. |
| P9 Demo kit & rehearsal | ⬜ todo | |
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
| 2026-12-04 | Trim for 8 GB: Prometheus req 512Mi / limit 1Gi; Redpanda `--memory=768M`, req 1Gi / limit 1Gi | Sum of memory requests now ~4 GB of ~7.5 GB allocatable; contract unchanged (processor 4 replicas). Redpanda at 768M is untested on the cluster |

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
| `rollout_info` phase `Degraded` on abort + `exported_namespace` label | §4.6 | |
| `isNaN()` available in Rollouts successCondition | §4.9 | |
| Grafana default datasource uid = `prometheus` | §4.10 | |
| GitHub OIDC `thumbprint_list` optional in pinned AWS provider | P2 | |
| Trivy flags PyYAML 5.3.1 as CRITICAL | P3 | |
| ecr-credential-provider download URL | P4 | |
| kps chart: `prometheusOperator.tls.enabled: false` needed with webhooks off | §4.10 | |
| kustomize `images` transformer rewrites the Rollout's container image | §4.8 / P6 | |

## Cost log
| Date | Hours up | Est. cost | Notes |
|---|---|---|---|
