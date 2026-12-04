# FleetPulse demo kit (BUILD_PLAN §7, §10)

Five-minute live demo of canary release, auto-abort, alerting and teardown on one k3s node.
Status: script and Q&A written. **Not yet rehearsed live.** The three rehearsals and the backup recording are still open (see the bottom of this file).

## Before you start

| Check | How |
|---|---|
| AWS profile is `fleetpulse`, region `ap-southeast-1` | `_common.ps1` sets both |
| Windows Terminal, not conhost | `kubectl argo rollouts ... -w` garbles on conhost |
| Telegram token and chat id in env vars | `scripts/secrets.ps1` (never in Git) |
| Dead-man switch deadline is after the demo | `up.ps1` prints it; default 240 min |
| On branch `main`, clean tree | demo scripts refuse other branches; `git status` |

Cost: the node runs for the demo window only. See the cost section at the bottom and the verify item before quoting a price.

## Script (about 5 minutes)

| Time | Say / do | Command |
|---|---|---|
| −10 min | Environment up. Tunnel and UIs open, including the map. Baseline Healthy. Phone on screen. | `up.ps1`, `ui.ps1`, `demo-reset.ps1 -Baseline` |
| 0:00 | Start **both** at once: silence 5 trucks and ship the good release. Narrate the map and Grafana: "50 trucks, SLO 99% processed within 5 s". | `demo-silence.ps1 -Count 5`; `demo-release.ps1 -Good` |
| 0:15 | 5 pins turn grey. Argo CD syncs; canary at 25%. | `kubectl argo rollouts get rollout processor -n fleet -w` |
| ~1:15 | Phone shows **one** grouped VehicleSilent alert. Open the runbook link, then restore. | `demo-silence.ps1 -Restore` |
| ~1:40 | Good release analysis passed; 100%, version v1.1.0 on the dashboard. Resolved message arrives. | none |
| 2:00 | Bad release (slow-dependency regression). | `demo-release.ps1 -Bad` |
| ~2:30 | Canary at 25%. About a quarter of the pins turn grey; canary p95 climbs on Grafana. | rollout watch |
| ~2:50 | AnalysisRun fails, so the rollout **auto-aborts**. Stable pods are never stopped; grey pins recover. | rollout watch |
| ~3:20 | `RolloutAborted` alert on the phone. "Git is the source of truth": revert. | `demo-reset.ps1` |
| 3:50 | Healthy again in seconds. Show the CI run where Trivy blocked a CRITICAL CVE before it reached ECR. | browser |
| 4:30 | Close: "The same metrics page humans and gates releases. At-least-once, order-safe writes. Zero inbound ports, no static keys. Destroyed after use." | none |
| after | Tear down. | `down.ps1` |

Backup: if AWS or the Wi-Fi fails, play the recorded video and walk through the repo.

### Commands and what they do

- `up.ps1 [-DeadManMinutes 240]`: applies Terraform if no node exists, starts a stopped node, waits for SSM and the cluster, and reports the dead-man deadline.
- `ui.ps1` / `ui.ps1 -Stop`: port-forwards Argo CD (http://localhost:8081), Grafana (http://localhost:3000/d/fleet-health), the rollouts dashboard (http://localhost:3100/rollouts/fleet) and the fleet map (http://localhost:8080).
- `demo-silence.ps1 -Count 5` / `-Restore`: silences five trucks so VehicleSilent fires; `-Restore` lets them report again.
- `demo-release.ps1 -Good` / `-Bad`: sets the release patch to a good or bad version, commits and pushes it. **Pushes to `main`.**
- `demo-reset.ps1` / `-Baseline`: reverts the bad release (git revert) or resets to baseline. **Pushes to `main`.**
- `down.ps1`: destroys the k3s stack. Run it every time.

## Expected screens

| Moment | What the audience should see |
|---|---|
| Baseline | Argo CD apps Synced and Healthy; Grafana "SLO error budget remaining (1 h)" gauge green; 50 pins moving |
| Good release | Rollout steps 25% → 100% in the rollouts dashboard; AnalysisRun Successful; version label v1.1.0 |
| Silenced trucks | 5 grey pins; one grouped VehicleSilent on Telegram |
| Bad release | AnalysisRun Failed on `e2e-p95` (limit 1 failure); rollout Degraded/Aborted; stable replicas still available |
| Alert | `RolloutAborted` on Telegram with the rollout name and "stable version still serving" |
| Recovery | Rollout Healthy; grey pins recover |

The earlier stack check (2026-12-04, before this script was written) confirmed the abort and reset steps in Prometheus and the cluster. It did not confirm the phone messages. It is not a full rehearsal.

## Q&A (speaker notes, BUILD_PLAN §10)

| Likely question | Answer in one line |
|---|---|
| What does canary weight mean for a Kafka consumer? | Partition share through the consumer group. Rebalances are cheap with cooperative-sticky and a graceful close. At scale I'd canary by fleet cohort or a mirrored consumer group. |
| `vehicle_id` as a Prometheus label at 100k trucks? | Demo only. At scale, silence detection lives in the stream processor's per-vehicle state (aggregated by geo cell), and Prometheus gets aggregates. |
| Why does fleet-map, not the processor, export "last seen"? | Liveness must come from the state store, not from the workers being deployed. Otherwise every rollout or pod restart erases the evidence for the trucks it was handling. |
| Device timestamps, clock skew, store-and-forward backfill? | The SLO and canary use `recv_ts` (stamped at ingest). Device age is a separate freshness signal, so backfilled points don't page falsely. |
| Zero data loss? | No. At-least-once delivery with idempotent, timestamp-guarded writes. Production: RF 3, `acks=all`, `min.insync.replicas=2`, real fsync. |
| Local `terraform apply`, admin kubeconfig in SSM? | Ephemeral personal sandbox. Production: plan and apply in CI through OIDC with approvals, a private API endpoint, short-lived OIDC kube auth. |
| Burn rate 14.4 over 5m/1m? | Windows shrunk for a 5-minute demo. Production uses the SRE-workbook pairs 1h/5m (14.4) and 6h/30m (6). |
| Supply chain beyond Trivy? | Next: SBOM (syft), keyless cosign signing in CI through OIDC, Kyverno `verifyImages` at admission. |
| Why HTTP ingest? | The receiver stands in for an MQTT or TCP device gateway. The pipeline after it is the same. |

## Cost

- The node type is `m7i-flex.large` (8 GB), not the `t3.xlarge` in the original plan table. **[verify] Look up its on-demand price in ap-southeast-1 before quoting a $/hr figure.** The plan's $0.22/hr applies to the old instance type.
- Month-to-date AWS cost checked 2026-12-04 by Cost Explorer: about $0. Budget `fleetpulse-monthly` limit $10, actual spend $0.
- Cap: $50/month (project rule).

## Open before the demo is "done"

- [ ] Rehearsal 1, 2, 3 end to end, each with `up.ps1` → `down.ps1`. **Needs approval to run `up.ps1` (costs money).**
- [x] Phone check: Telegram delivery of VehicleSilent, RolloutAborted and both resolved messages confirmed by the user (rehearsal 1, 2026-12-04).
- [ ] Backup screen recording of the 5-minute run. Needs the user.
- [ ] Look up the m7i-flex.large price and record it in STATUS.md.
