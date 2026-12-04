# FleetPulse: Build Plan (Option B: k3s on one EC2) · v3

> **For AI agents and humans.** Read `CLAUDE.md` first. Build **phase by phase** (§6).
> Every phase ends with **Done when** checks; run them, then tick the phase in `docs/STATUS.md`.
> §4 **Contracts** is the single source of truth (names, ports, env vars, metrics, alerts, configs). Do not invent alternatives.
> If a contract must change, edit §4 first, then the code.
> Items tagged **[verify]** depend on tool versions: confirm them against the pinned version's docs before relying on them.
> v2 applied the first staff-architect review; v3 applies the re-review (3 blockers, 3 major, 9 minor). See `docs/STATUS.md` → Review log.
> **v4 (2026-12-04)** records what the first real build changed: node `m7i-flex.large` (8 GB), pod CIDR `10.44.0.0/16`, Redpanda `768M`,
> topic Job admin host, RolloutAborted `phase=~"Abort|Degraded"`, immutable OIDC subject. Live status: `docs/STATUS.md`. Replication steps: `docs/MANUAL_STEPS.md`.

---

## 1. Objective

**One line:** A GPS fleet-telemetry platform that **watches itself**. It pages a human when trucks go silent and
**automatically aborts a release** that makes telemetry stale.

**What the 5-minute live demo must show** (full script in §7):
1. A live map of 50 simulated trucks and a Grafana fleet-health dashboard, all green.
2. 5 trucks go silent → their pins turn grey → **one** grouped Telegram alert with a runbook link → restore → "resolved" message.
3. A good release through GitOps → Argo Rollouts canary → analysis passes → promoted.
4. A bad release (slow processor) → ~¼ of pins turn grey (the canary's partitions) → canary analysis fails → **automatic abort**
   → `RolloutAborted` alert → `git revert` restores the desired state.

**Success criteria**
| # | Criterion |
|---|---|
| S1 | Environment goes from nothing to demo-ready with `scripts/up.ps1` in ≤ 20 min, with no manual fixes |
| S2 | `scripts/down.ps1` removes everything that costs per hour; `cost-check.ps1` prints nothing |
| S3 | After a bad release, `scripts/demo-reset.ps1` returns everything to Healthy in < 1 min |
| S4 | No secrets, credentials, or employer/customer identifiers in Git. *The personal sandbox account ID appears in ECR image URIs and CI logs; AWS does not treat account IDs as secrets. Accepted.* |
| S5 | Total AWS spend for the whole build plus rehearsals < $10 |
| S6 | Rehearsed 3× end to end within 5:00; backup video recorded |

**Non-goals (do not build):** HA or multi-node clusters, public ingress/TLS, customer portal, multi-region, Kafka durability tuning,
EKS (Phase 11, later), and any component not listed in §4.

---

## 2. Tools

### 2.1 Workstation (Windows, PowerShell 5.1)
| Tool | Purpose | Install |
|---|---|---|
| git, gh | Repo, GitHub auth | already installed |
| Terraform ≥ 1.10 | IaC (S3 native locking `use_lockfile`) | already installed |
| AWS CLI v2 | AWS access, ECR, SSM | `winget install Amazon.AWSCLI` |
| Session Manager plugin | SSM shell **and the kube-API tunnel** | `winget install Amazon.SessionManagerPlugin` |
| kubectl | Cluster access | `winget install Kubernetes.kubectl` |
| Helm 3 | Install Argo CD at bootstrap | `winget install Helm.Helm` |
| kubectl-argo-rollouts | Watch and abort rollouts | GitHub release binary, **renamed to `kubectl-argo-rollouts.exe`** and placed on PATH |
| Python 3.12 | Local app tests | check `python --version` |
| Docker Desktop | *Optional:* local image builds | `winget install Docker.DockerDesktop` |

### 2.2 Platform components (in the cluster)
| Component | Role | Delivered via |
|---|---|---|
| k3s (**pinned** `INSTALL_K3S_VERSION`) | Single-node Kubernetes | EC2 user_data |
| Argo CD | GitOps controller | Helm in `bootstrap.ps1` (it does **not** manage itself) |
| Argo Rollouts | Canary + analysis + abort | Argo CD multi-source app (chart + `$values`) |
| kube-prometheus-stack | Prometheus, Alertmanager, Grafana, operator | Argo CD multi-source app (chart + `$values`) |
| Redpanda (dev-container mode) | Kafka-compatible queue, 1 pod | Plain StatefulSet manifest |
| **Valkey 8** | Last-known-position cache (BSD-licensed Redis fork) | Plain Deployment manifest |

### 2.3 Application stack
Python 3.12 · FastAPI + uvicorn · `confluent-kafka` · `redis` (redis-py, works with Valkey) · `prometheus_client` · `pydantic` v2 · `pytest` · `ruff`.

### 2.4 CI/CD
GitHub Actions · `aws-actions/configure-aws-credentials` (OIDC, no static keys) · `aws-actions/amazon-ecr-login` · Trivy
(`aquasecurity/trivy-action`, DB from `public.ecr.aws/aquasecurity/trivy-db`) · `kustomize` (CI; locally `kubectl kustomize`) · `kubeconform` (+ datreeio CRDs-catalog schemas).
**Third-party actions are pinned by commit SHA.**

> **Version rule:** pin exact versions (k3s, charts, images, actions, providers) and record them in `docs/STATUS.md` → *Pinned versions*. Never use `latest` or channels.

---

## 3. Architecture

### 3.1 Data and control flow
```mermaid
flowchart LR
  subgraph EC2["EC2 m7i-flex.large (8 GB) · k3s · ap-southeast-1 · NO inbound ports"]
    subgraph fleet["ns: fleet"]
      SIM[simulator<br/>50 trucks] -->|HTTP batch| RCV[receiver<br/>stamps recv_ts]
      RCV -->|produce gps.raw · 12 partitions| RP[(Redpanda)]
      RP -->|consumer group| PROC[processor ×4<br/>Argo Rollout]
      PROC -->|ts-guarded write| VK[(Valkey)]
      VK --> MAP[fleet-map<br/>Leaflet UI]
    end
    subgraph monitoring["ns: monitoring"]
      PROM[Prometheus kps] --> GRAF[Grafana]
      PROM --> AM[Alertmanager]
    end
    subgraph argo["ns: argocd / argo-rollouts"]
      ACD[Argo CD]
      ARO[Argo Rollouts]
    end
    PROC -. /metrics .-> PROM
    MAP -. /metrics per-vehicle last seen .-> PROM
    ARO -->|AnalysisRun PromQL| PROM
    ARO -->|promote / abort| PROC
  end
  LAPTOP[Laptop kubectl] -->|SSM port-forward over 443| EC2
  DEV[git push] --> GHA[GitHub Actions<br/>test · Trivy · build]
  GHA --> ECR[(Amazon ECR)]
  GHA -->|bump image tags| GIT[(gitops/ in repo)]
  GIT --> ACD --> fleet
  ECR -->|kubelet ecr-credential-provider<br/>+ node IAM role| EC2
  AM -->|team=fleetpulse only| TG[Telegram]
```

### 3.2 AWS footprint
| Stack | Resources | Lifetime | Cost |
|---|---|---|---|
| `infra/bootstrap` | S3 state bucket (versioned, SSE, public-access block) | permanent | ~$0 |
| `infra/global` | ECR repos ×4, GitHub OIDC provider + CI role, AWS Budget **$10** | permanent | cents |
| `infra/envs/k3s` | VPC, 1 public subnet, IGW, SG (**no inbound**), IAM instance role, EC2, SSM parameter | **up/down per session** | per hour: verify the `m7i-flex.large` price in ap-southeast-1 before quoting (see §8) |

Design choices you can defend in the interview:
- **Zero inbound ports.** kubectl reaches the API through an **SSM port-forwarding tunnel** over outbound 443. That works on guest Wi-Fi and needs no IP allow-listing or SSH.
- **No NAT gateway.** The instance gets a public IP for *egress only* (packages, ECR, SSM).
- **No static AWS keys.** CI uses GitHub OIDC; the kubelet pulls from ECR using the node role.
- **Single repo with a `gitops/` folder** for simplicity. Production would use a separate config repo; say so.
- **Admin kubeconfig in SSM SecureString** is acceptable only because the cluster is ephemeral in a sandbox account. Production would use short-lived OIDC kube auth.

### 3.3 Kubernetes layout
| Namespace | Contents | Helm release / name |
|---|---|---|
| `argocd` | Argo CD | release `argocd` |
| `argo-rollouts` | Rollouts controller + dashboard | release `argo-rollouts` |
| `monitoring` | kube-prometheus-stack, Telegram Secret + AlertmanagerConfig | release `kps`, `fullnameOverride: kps` |
| `fleet` | redpanda, valkey, simulator, receiver, processor, fleet-map, PodMonitor, PrometheusRule, AnalysisTemplate, dashboard | — |

UIs are reached with `kubectl port-forward` through the tunnel (`scripts/ui.ps1`, safe to re-run).

---

## 4. Contracts (single source of truth)

### 4.1 Global names
| Item | Value |
|---|---|
| AWS region / CLI profile | `ap-southeast-1` / `fleetpulse` (**personal sandbox account**) |
| Tags on every AWS resource | `Project=fleetpulse`, `Env=<bootstrap\|global\|k3s>`, `ManagedBy=terraform` |
| Terraform state | bucket `fleetpulse-tfstate-<suffix>` (output of bootstrap); keys `global/terraform.tfstate`, `envs/k3s/terraform.tfstate`; `terraform init -backend-config="bucket=<name>"` |
| ECR repos | `fleetpulse/simulator`, `fleetpulse/receiver`, `fleetpulse/processor`, `fleetpulse/fleet-map` |
| Image tag | `sha-<7-char git sha>` (ECR tags IMMUTABLE) |
| SSM parameter | `/fleetpulse/k3s/kubeconfig` (SecureString, tier `Intelligent-Tiering`) |
| Kube API tunnel | local `127.0.0.1:16443` → instance `6443`; kubeconfig server `https://127.0.0.1:16443` |
| Local kubeconfig | `$HOME\.kube\fleetpulse.yaml` |
| Prometheus URL (in-cluster) | `http://kps-prometheus.monitoring.svc:9090` |
| Grafana datasource uid | `prometheus` |
| K8s labels on the 4 apps | `app.kubernetes.io/name=<service>`, `app.kubernetes.io/part-of=fleetpulse`, `fleetpulse/scrape="true"` |
| Container port | named `http`, 8080, on all 4 apps |
| Cluster CIDRs | VPC `10.42.0.0/16`; pods `10.44.0.0/16` (k3s `--cluster-cidr`); services: k3s default. **Pod and VPC ranges must not overlap**: the first build did, and DNS and metrics-server timed out |

### 4.2 Services (namespace `fleet`, HTTP port 8080; **all 4** expose `GET /healthz` and `GET /metrics`)
| Service | Extra endpoints | Env vars (default) |
|---|---|---|
| simulator | `POST /admin/silence {"count":5}`, `POST /admin/restore` | `VEHICLE_COUNT=50`, `INTERVAL_SECONDS=1`, `RECEIVER_URL=http://receiver.fleet.svc:8080/v1/positions`, `CENTER_LAT=13.7563`, `CENTER_LON=100.5018` |
| receiver | `POST /v1/positions` (batch ≤ 500, returns 202) | `KAFKA_BOOTSTRAP=redpanda.fleet.svc:9092`, `KAFKA_TOPIC=gps.raw` |
| processor | — | `KAFKA_BOOTSTRAP`, `KAFKA_TOPIC=gps.raw`, `KAFKA_GROUP=fleet-processor`, `VALKEY_URL=redis://valkey.fleet.svc:6379/0`, `PROCESS_DELAY_MS` (code default 0; set only by the release patch, §4.8). Extra probe: `GET /readyz` returns 200 only after the consumer has been assigned partitions at least once |
| fleet-map | `GET /` (Leaflet + OSM tiles, polls every 2 s), `GET /v1/vehicles` | `VALKEY_URL`, `STALE_AFTER_SECONDS=10` |

- Every service has `APP_VERSION`. The default comes from Docker build ARG `APP_VERSION` = image tag; the processor's is overridden by the release patch (§4.8).
- `PROCESS_DELAY_MS` is the **fault-injection knob**: it simulates a slow-dependency regression shipped in a release.
- fleet-map draws a pin **grey** when `now - ts > STALE_AFTER_SECONDS`.

### 4.3 Position message (JSON value on `gps.raw`)
```json
{"vehicle_id": "TRK-001", "ts": 1733300000.123, "recv_ts": 1733300000.140,
 "lat": 13.7563, "lon": 100.5018, "speed_kmh": 42.5, "heading_deg": 180, "ignition": true}
```
- `vehicle_id` pattern `TRK-\d{3}`. `ts` is the **device** time (epoch s, float). `recv_ts` is **stamped by the receiver**; clients never send it.
- Validation failure → HTTP 422 and `fleet_ingest_rejected_total` +1.

### 4.4 Kafka, consumer and Valkey
| Item | Value |
|---|---|
| Topic | `gps.raw`, **12 partitions**, RF 1. Created only by the topic Job (§P6); broker auto-create **disabled** |
| Message key | `vehicle_id` (each truck stays on one partition) |
| Consumer group / replicas | `fleet-processor` / **4** (canary at 25% = 1 pod ≈ 3 partitions ≈ ¼ of trucks) |
| Producer config (receiver) | `allow.auto.create.topics=false`, `acks=all`, `linger.ms=20` |
| Consumer config (processor) | `partition.assignment.strategy=cooperative-sticky`, `session.timeout.ms=10000`, `heartbeat.interval.ms=3000`, `auto.offset.reset=latest`, `allow.auto.create.topics=false`, `enable.auto.commit=true`, `enable.auto.offset.store=false` (call `store_offsets(msg)` **only after** the Valkey write) |
| Graceful shutdown | FastAPI lifespan sets a `threading.Event` → the **poll thread** leaves its loop and calls `consumer.close()` itself (sends LeaveGroup; never call `close()` from another thread while `poll()` runs) → lifespan joins the thread (timeout 20 s). `terminationGracePeriodSeconds: 30` |
| Valkey write | Lua script, atomic: update hash `vehicle:{vehicle_id}:last_pos` (fields `lat lon speed_kmh heading_deg ts`) **only if `ts` > the stored `ts`**; `SADD fleet:vehicles {vehicle_id}` |
| Delivery semantics | **At-least-once**; the write is idempotent and order-safe thanks to the ts guard. Not "zero data loss" (RF 1, dev-container mode) |

### 4.5 Metrics (names fixed: dashboards, alerts and analysis depend on them)
| Metric | Type | Labels | Emitted by |
|---|---|---|---|
| `fleet_points_sent_total` | Counter | — | simulator |
| `fleet_points_received_total` | Counter | — | receiver |
| `fleet_ingest_rejected_total` | Counter | — | receiver |
| `fleet_points_processed_total` | Counter | — | processor |
| `fleet_processing_errors_total` | Counter | — | processor |
| `fleet_e2e_latency_seconds` | Histogram, buckets `0.1,0.25,0.5,1,2,5,10,30,60` | — | processor: `now - recv_ts` after the Valkey write |
| `fleet_device_age_seconds` | Histogram, same buckets | — | processor: `now - ts` (device freshness; informational) |
| `fleet_vehicle_last_seen_timestamp_seconds` | Gauge | `vehicle_id` | **fleet-map**, via a custom collector: on each scrape it reads `SMEMBERS fleet:vehicles` and the `ts` field of every `vehicle:{id}:last_pos` (one pipeline) from Valkey |
| `fleet_app_info` | **Gauge** = 1 (not `Info`) | `version` | all 4 services |

- Prometheus adds `namespace` and `pod`; the PodMonitor adds `rollouts_pod_template_hash` (§4.9).
- Python `prometheus_client` renders `le="5.0"`, so PromQL must use `le=~"5(\\.0)?"`.
- **Why fleet-map emits the last-seen gauge:** Valkey is the source of truth, and fleet-map (1 replica, plain Deployment) is never touched by a canary.
  If processor pods emitted it, a silent truck's series would vanish whenever a rollout or restart removed the pod that last held its partition, and the alert would break mid-demo.
  The series lives as long as the truck is in `fleet:vehicles`, which is never cleared.

### 4.6 Alerts: PrometheusRule `fleet-alerts` (namespace `fleet`)
Every rule carries labels `team: fleetpulse` and `namespace: fleet`, plus these annotations:
- `summary`: one plain sentence saying what happened.
- `impact`: one plain sentence saying who or what is affected.
- `dashboard_url`: the **local** dashboard to check (`http://localhost:3000/d/fleet-health`, or `http://localhost:3100/rollouts/fleet` for RolloutAborted). Works only on the demo laptop.
- `runbook_url` → `https://github.com/<owner>/fleetpulse/blob/main/docs/runbooks/<AlertName>.md` (opens on a phone).

Annotation text must not contain `<`, `>` or `&` (Telegram HTML, §4.7). Message layout is defined by `gitops/platform/alert-message.tmpl` (§4.7).

```yaml
groups:
- name: fleet
  interval: 10s
  rules:
  - alert: VehicleSilent
    expr: time() - max by (namespace, vehicle_id) (fleet_vehicle_last_seen_timestamp_seconds{namespace="fleet"}) > 30
    for: 10s
    labels: {severity: warning, team: fleetpulse, namespace: fleet}
  - alert: IngestStopped
    expr: (sum by (namespace) (rate(fleet_points_received_total{namespace="fleet"}[1m])) == 0)
          or absent(fleet_points_received_total{namespace="fleet"})
    for: 3m                                 # 3m, not 1m: avoids a false page while up.ps1 is still starting the receiver
    labels: {severity: critical, team: fleetpulse, namespace: fleet}
  - alert: TelemetryFreshnessSLOBurn        # SLO: 99% of points processed within 5 s of receipt
    expr: |
      (1 - sum by (namespace) (rate(fleet_e2e_latency_seconds_bucket{namespace="fleet",le=~"5(\\.0)?"}[5m]))
         / sum by (namespace) (rate(fleet_e2e_latency_seconds_count{namespace="fleet"}[5m]))) > (14.4 * 0.01)
      and
      (1 - sum by (namespace) (rate(fleet_e2e_latency_seconds_bucket{namespace="fleet",le=~"5(\\.0)?"}[1m]))
         / sum by (namespace) (rate(fleet_e2e_latency_seconds_count{namespace="fleet"}[1m]))) > (14.4 * 0.01)
    for: 1m
    labels: {severity: critical, team: fleetpulse, namespace: fleet}
  - alert: RolloutAborted
    expr: max by (exported_namespace, name) (rollout_info{exported_namespace="fleet", phase=~"Abort|Degraded"}) == 1
    labels: {severity: critical, team: fleetpulse, namespace: fleet}
    # Verified 2026-12-04 on argo-rollouts 2.43.12: an aborted canary reports phase="Abort" (not "Degraded"); the regex covers both.
    # The label exported_namespace is confirmed. Fallback if a future version changes it:
    # increase(rollout_events_total{exported_namespace="fleet",reason="RolloutAborted"}[2m]) > 0
```
- Burn-rate windows are shrunk for the demo (production: 1h/5m at 14.4 and 6h/30m at 6). Say so in the interview.
- SLO budget panel window: 1 h.
- **Expected timings:** VehicleSilent reaches the phone ~55–75 s after silence; resolved ~10–45 s after restore; RolloutAborted ~25–40 s after abort.

### 4.7 Alert routing (created by `scripts/secrets.ps1` in namespace `monitoring`, **never committed**)
```yaml
apiVersion: v1
kind: Secret
metadata: {name: telegram-bot, namespace: monitoring}
stringData: {token: <from $env:TELEGRAM_BOT_TOKEN>}
---
apiVersion: monitoring.coreos.com/v1alpha1
kind: AlertmanagerConfig
metadata: {name: fleet-telegram, namespace: monitoring, labels: {fleetpulse/amcfg: "true"}}
spec:
  route:
    receiver: telegram
    matchers: [{name: team, value: fleetpulse, matchType: "="}]
    groupBy: [alertname, namespace]
    groupWait: 15s
    groupInterval: 30s
    repeatInterval: 1h
  receivers:
  - name: telegram
    telegramConfigs:
    - botToken: {name: telegram-bot, key: token}
      chatID: <int64 from $env:TELEGRAM_CHAT_ID>
      sendResolved: true
```
Only `team=fleetpulse` alerts reach the phone or the inbox. Watchdog and the chart's default alerts go to the null receiver.

**Two channels, one message.** Telegram and email both render `gitops/platform/alert-message.tmpl`. The same alert text goes to both.
- Route: top route `receiver: telegram`; children `[{receiver: telegram, continue: true}, {receiver: email}]`. Both children match every alert. `continue: true` lets the alert fall through to the email child. Without it, only Telegram sends.
- Template delivery: `scripts/secrets.ps1` reads `gitops/platform/alert-message.tmpl` and embeds it as YAML block scalars (`message`, `html`). No `kps-values` change, so no `templateFiles` [verify not needed].
- Telegram: `parseMode: HTML`, `message` = the template. Values are escaped with `| html` in the template.
- Email: `to` = `$env:ALERT_EMAIL_TO`, `from` = `$env:ALERT_SMTP_USER`, `smarthost: smtp.gmail.com:587`, `requireTLS: true`, `authUsername` = `$env:ALERT_SMTP_USER`, `authPassword` = Secret `alert-email` key `password` (from `$env:ALERT_SMTP_PASSWORD`, spaces removed). `headers.Subject` = `[FleetPulse][<STATUS>] <alert name>`. `html` and `text` = the template.
- The Gmail app password is created by the user in their Google account. No credential is created by Claude or by the scripts.
- Env vars checked by `up.ps1` before anything costs money: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `ALERT_EMAIL_TO`, `ALERT_SMTP_USER`, `ALERT_SMTP_PASSWORD`.
- Timestamps in messages are UTC (Alertmanager templates have no time zone function). [verify]

Telegram parses messages as HTML by default: alert annotations and runbook URLs must not contain `<`, `>` or `&`, or `sendMessage` returns 400 and the alert is lost. Templates escape values with `| html`.
[verify] Alertmanager and the CRD field names (`message`, `parseMode`, `html`, `text`, `headers`, `authPassword`, `continue`) against the pinned version before relying on them.

#### 4.7a Drill console (`scripts/drill.ps1`, local only)
- Serves `http://localhost:8090/?t=<token>` with HttpListener. Listens on localhost only. Every API call needs the token header.
- Buttons: Silence 5 trucks, Restore trucks, Ship good release, Ship bad release, Reset, Send test alert.
- Push buttons (good, bad, reset) ask for confirmation in the browser first.
- Test alert: POST to Alertmanager (`kps-alertmanager` port-forward) with labels `team=fleetpulse`, `alertname=DrillTestAlert`. Reaches phone and inbox without touching the fleet.
- One action at a time. Action output goes to the log panel.

### 4.8 Releases and canary
- **CI** changes only image tags (`kustomize edit set image` in `gitops/fleet/base/kustomization.yaml`).
- **Demo scripts** change only `gitops/fleet/base/processor-release-patch.yaml`, a **JSON6902 patch** (not strategic-merge) that appends env `APP_VERSION` and `PROCESS_DELAY_MS`.
  Kustomize has no schema for the `Rollout` CRD, so a strategic-merge patch would **replace** the whole `containers` list and drop the image, ports and probes.
  ```yaml
  # gitops/fleet/base/kustomization.yaml (excerpt)
  patches:
  - path: processor-release-patch.yaml
    target: {group: argoproj.io, version: v1alpha1, kind: Rollout, name: processor}
  ```
  ```yaml
  # gitops/fleet/base/processor-release-patch.yaml (baseline)
  - {op: add, path: /spec/template/spec/containers/0/env/-, value: {name: APP_VERSION, value: v1.0.0}}
  - {op: add, path: /spec/template/spec/containers/0/env/-, value: {name: PROCESS_DELAY_MS, value: "0"}}
  ```
  - The base Rollout's env list must **not** contain `APP_VERSION` or `PROCESS_DELAY_MS` (no duplicates). The processor container is `containers[0]`.
  - Baseline: `APP_VERSION=v1.0.0`, `PROCESS_DELAY_MS=0`.
  - Good: `v1.1.0`, `0`.
  - Bad: `v1.2.0-bad`, **`200`**. The canary then handles ~5 msg/s against ~12.5 msg/s arriving on its 3 partitions, so lag grows ~0.6 s per second.
    That is enough to fail analysis and grey ~¼ of the pins, but it stays under the 30 s VehicleSilent threshold until the abort (§4.9 timings).
  - No CI run or new image is needed.
- Rollout `processor`: `replicas: 4`, canary **without traffic routing** (weight = pod ratio = partition share):
  `setWeight 25 → pause 20s → analysis fleet-canary-health → setWeight 50 → pause 10s → (100%)`.

### 4.9 Canary analysis: AnalysisTemplate `fleet-canary-health`
```yaml
args: [{name: canary-hash}]        # Rollout passes valueFrom.podTemplateHashValue: Latest
metrics:
- name: e2e-p95
  interval: 10s
  count: 3
  failureLimit: 1
  successCondition: len(result) > 0 && !isNaN(result[0]) && result[0] < 5    # [verify] isNaN available in pinned Rollouts
  provider:
    prometheus:
      address: http://kps-prometheus.monitoring.svc:9090
      query: |
        histogram_quantile(0.95, sum by (le) (rate(fleet_e2e_latency_seconds_bucket{namespace="fleet",rollouts_pod_template_hash="{{args.canary-hash}}"}[1m])))
- name: error-rate
  interval: 10s
  count: 3
  failureLimit: 1
  successCondition: len(result) > 0 && !isNaN(result[0]) && result[0] < 0.01
  provider:
    prometheus:
      address: http://kps-prometheus.monitoring.svc:9090
      query: |
        sum(rate(fleet_processing_errors_total{namespace="fleet",rollouts_pod_template_hash="{{args.canary-hash}}"}[1m]))
        / clamp_min(sum(rate(fleet_points_processed_total{namespace="fleet",rollouts_pod_template_hash="{{args.canary-hash}}"}[1m])), 1e-9)
```
- The gate is the SLO threshold (5 s). With `PROCESS_DELAY_MS=200` the canary's lag grows ~0.6 s/s, so p95 at the first measurement (~Ready+20 s) interpolates to roughly 10–25 s (buckets 10/30) and the run fails clearly.
- Abort math: measurement 1 fails (the one tolerated failure), measurement 2 fails → abort at **~Ready+30 s**, when canary lag is ≈ 18 s.
  That is above the 10 s grey-pin threshold and below the 30 s VehicleSilent threshold. After the abort, stable pods take the partitions back and catch up from committed offsets.
- The canary pod becomes Ready only via `/readyz` (partitions assigned, §4.2), so analysis never measures a pod that isn't consuming yet.
- PodMonitor `fleet` (namespace `fleet`): selector `fleetpulse/scrape: "true"`, `podMetricsEndpoints: [{port: http, path: /metrics, interval: 5s}]`, relabeling
  `sourceLabels: [__meta_kubernetes_pod_label_rollouts_pod_template_hash] → targetLabel: rollouts_pod_template_hash`.
  The 5 s scrape guarantees ≥ 2 samples for `rate(...[1m])` at the first measurement, so an empty result doesn't use up the tolerated failure.
- **Expected timings:** good release ≈ 80–100 s to fully promoted; bad release aborted ≤ 40 s after the canary pod is Ready.

### 4.10 kube-prometheus-stack values (required keys)
```yaml
fullnameOverride: kps
kubeControllerManager: {enabled: false}     # k3s embeds these; default alerts would be permanently red
kubeScheduler: {enabled: false}
kubeProxy: {enabled: false}
kubeEtcd: {enabled: false}
prometheusOperator:
  admissionWebhooks: {enabled: false}       # avoids caBundle fights with Argo CD selfHeal
  tls: {enabled: false}                     # REQUIRED with webhooks off: otherwise the operator mounts secret kps-admission,
                                            # which only the (now disabled) webhook Job creates → pod stuck ContainerCreating
                                            # [verify] against the pinned chart; harmless if no longer needed
prometheus:
  prometheusSpec:
    retention: 2d
    podMonitorSelectorNilUsesHelmValues: false
    serviceMonitorSelectorNilUsesHelmValues: false
    ruleSelectorNilUsesHelmValues: false
alertmanager:
  alertmanagerSpec:
    alertmanagerConfigSelector: {matchLabels: {fleetpulse/amcfg: "true"}}
    alertmanagerConfigMatcherStrategy: {type: None}
grafana:
  sidecar:
    dashboards: {enabled: true, searchNamespace: ALL}
    datasources: {defaultDatasourceEnabled: true}   # [verify] the uid is "prometheus" or set it explicitly
```
Argo Rollouts values: `controller.metrics.enabled: true`, `controller.metrics.serviceMonitor.enabled: true` (interval 10s), `dashboard.enabled: true`.

---

## 5. Repository layout
```
fleetpulse/
├─ CLAUDE.md  README.md  .gitignore  .gitattributes       # *.sh *.yaml *.yml *.tf *.tftpl → eol=lf
├─ apps/{simulator,receiver,processor,fleet-map}/        # app/, tests/, Dockerfile, requirements.txt (+ fleet-map static/)
├─ infra/
│  ├─ bootstrap/                 # state bucket (local state)
│  ├─ global/                    # ECR, GitHub OIDC + CI role, budget
│  └─ envs/k3s/                  # VPC, SG, IAM, EC2, SSM param, user_data.sh.tftpl
├─ gitops/
│  ├─ bootstrap/root-app.yaml    # app-of-apps
│  ├─ apps/                      # argo-rollouts.yaml, kube-prometheus-stack.yaml, data.yaml, fleet.yaml
│  ├─ platform/                  # argocd-values.yaml, argo-rollouts-values.yaml, kps-values.yaml
│  ├─ data/                      # redpanda.yaml, valkey.yaml, topic-job.yaml
│  └─ fleet/
│     ├─ base/                   # deployments, rollout, services, podmonitor, rules, analysistemplate, dashboard CM,
│     │                          # kustomization.yaml (images), processor-release-patch.yaml
│     └─ overlays/k3s/           # (overlays/eks later)
├─ .github/workflows/  ci.yml  release.yml
├─ scripts/   _common.ps1 up.ps1 down.ps1 tunnel.ps1 kubeconfig.ps1 bootstrap.ps1 secrets.ps1 ui.ps1
│             demo-silence.ps1 demo-release.ps1 demo-reset.ps1 cost-check.ps1
└─ docs/      BUILD_PLAN.md STATUS.md DEMO.md MANUAL_STEPS.md runbooks/
```

---

## 6. Build phases
Each phase lists **Goal → Build → Done when**. Do not start a phase until the previous one's checks pass.
⚠️ = needs **explicit user approval** (it costs money or publishes something). Scripts that push to Git are run by the user, or by the agent only after asking.

### P0: Workstation and accounts
**Build**
1. Install the missing tools (§2.1).
2. `aws configure --profile fleetpulse` (region `ap-southeast-1`) on a **personal sandbox account**.
3. ⚠️ Create the GitHub repo `fleetpulse`, **public** (decided 2026-12-04; Argo CD reads it without credentials). Creating it still needs the user's go-ahead.
4. `git init`; add `.gitignore` (`*.tfstate*`, `.terraform/`, `*.tfvars`, `.venv/`, `__pycache__/`, `*.local.*`) and `.gitattributes`.

**Done when:** `aws sts get-caller-identity --profile fleetpulse` returns the sandbox account; `kubectl version --client`, `helm version`,
`terraform version`, `gh auth status`, `session-manager-plugin --version` and `kubectl argo rollouts version` all succeed.

### P1: Applications
**Goal:** 4 small services that honour §4.2–§4.5 exactly.
**Build**
- simulator: N trucks random-walking around the centre; batches POSTed every `INTERVAL_SECONDS`; silence/restore admin API.
- receiver: pydantic validation → stamp `recv_ts` → async produce with key `vehicle_id` (producer config §4.4); flush on shutdown.
- processor: consumer config and graceful shutdown exactly as §4.4 → optional `PROCESS_DELAY_MS` sleep → Lua ts-guarded write → `store_offsets` → metrics.
- fleet-map: `/v1/vehicles` from Valkey; Leaflet page; grey pin when stale; custom `prometheus_client` collector for `fleet_vehicle_last_seen_timestamp_seconds` (§4.5). If Valkey is unreachable, the collector yields nothing and logs a warning; it must not fail `/metrics`.
  It implements `describe()`, so registering it never calls `collect()` (and Valkey) at startup.
- processor also serves `/readyz` (503 until partitions are assigned once, then 200).
- All 4: `/healthz`, `/metrics`, `fleet_app_info` Gauge, `APP_VERSION` from build ARG.
- Dockerfiles: `python:3.12-slim` (pinned digest), non-root user, `pip install --no-cache-dir`, `ARG APP_VERSION`, `EXPOSE 8080`.
- Unit tests use fakes or mocks for Kafka and Valkey. Required tests:
  - the processor's poll thread calls `consumer.close()` after the stop event (§4.4);
  - the ts guard rejects older positions;
  - the receiver sets `recv_ts` and rejects invalid IDs with 422;
  - the fleet-map collector emits one series per vehicle in a fake Valkey, with the stored `ts`;
  - processor `/readyz` returns 503 before assignment and 200 after.

**Done when:** `python -m pytest apps/<service>` passes for all 4; `ruff check apps` is clean; (if Docker is present) `docker build` succeeds.

### P2: Terraform bootstrap and global
**Build**
- `infra/bootstrap` (local state): state bucket `fleetpulse-tfstate-<random suffix>`; output its name.
- `infra/global` (S3 backend, `use_lockfile = true`, init with `-backend-config`):
  - ECR repos (§4.1): `scan_on_push`, `IMMUTABLE`, lifecycle keeps the last 15 images.
  - GitHub OIDC provider (variable `create_github_oidc_provider`, default true; `thumbprint_list` optional [verify] provider version).
  - Role `fleetpulse-ci`. Trust uses `StringEquals` on `token.actions.githubusercontent.com:aud = sts.amazonaws.com` **and**
    `token.actions.githubusercontent.com:sub = repo:<owner>/fleetpulse:ref:refs/heads/main`. Don't use GitHub `environment:` in release.yml; it changes `sub`.
  - CI permissions: `ecr:GetAuthorizationToken` on `*` (the **only** wildcard: AWS doesn't support resource scoping for it), plus push/describe actions on the 4 repo ARNs only.
  - AWS Budget **$10/month**, email at 50% and 100% (`budget_email` from an untracked `*.tfvars`).
- Outputs: `ci_role_arn`, `ecr_registry`, `state_bucket`.

**Done when:** `fmt -check`, `validate`, and `plan` show only the expected resources. ⚠️ Apply after approval. ⚠️ `gh variable set AWS_CI_ROLE_ARN` / `ECR_REGISTRY`.

### P3: CI/CD pipelines
**Build**
- `ci.yml` (PR + push; top-level `permissions: {contents: read}` because the repo is public and accepts fork PRs): ruff → pytest (matrix of 4) → **Trivy fs scan** (`severity: CRITICAL`, `exit-code: 1`, `ignore-unfixed: true`)
  → `terraform fmt -check` + `validate` (`-backend=false`) → `kustomize build gitops/fleet/overlays/k3s | kubeconform -strict -summary`
  with schema locations `default` + `https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json`.
- `release.yml` (push to main, paths `apps/**`):
  - `concurrency: {group: release-main, cancel-in-progress: false}`; permissions `id-token: write`, `contents: write`.
  - Per service: if `aws ecr describe-images --repository-name fleetpulse/<svc> --image-ids imageTag=sha-<7>` succeeds, **skip** the build (immutable tags make re-runs safe).
  - Otherwise build with `--build-arg APP_VERSION=sha-<7>` → **Trivy image scan** (CRITICAL, `exit-code: 1`, `ignore-unfixed: true`) → push.
  - Bump job: `git pull --rebase origin main` → `kustomize edit set image` → commit `chore(gitops): images sha-xxx [skip ci]` → push.
    Retry `pull --rebase` + push up to 3 times; it can race with a `demo-release.ps1` push.
  - Env `TRIVY_DB_REPOSITORY=public.ecr.aws/aquasecurity/trivy-db`.

**Done when:**
- A push to main gives green runs, 4 images in ECR, and a bot commit with the tags. Re-running the workflow also passes (skip path).
- **Gate proof:** branch `demo/vulnerable-dep` (commit `d6221a1`) adds `PyYAML==5.3.1` (CVE-2020-14343, CRITICAL [verify that Trivy flags it]) and `ci.yml` fails at Trivy. Save the run URL for the demo.

### P4: k3s cluster stack (`infra/envs/k3s`)
**Build**
- VPC `10.42.0.0/16`, one public subnet, IGW and route. No NAT. Pods use `10.44.0.0/16` (k3s `--cluster-cidr`), so the two ranges never overlap.
- SG: **no inbound rules**; all outbound. Optional variable `api_allowed_cidr` (default `null`) adds 6443 from a /32 as a fallback only.
- IAM instance role:
  - `AmazonSSMManagedInstanceCore` (AWS-managed; required for SSM).
  - Inline ECR pull policy: `ecr:GetAuthorizationToken` on `*`, plus `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`, `ecr:BatchCheckLayerAvailability` on the 4 repo ARNs.
  - `ssm:PutParameter` on the exact parameter ARN.
- EC2:
  - AMI from SSM `/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id`.
  - `m7i-flex.large` (variable; 8 GB, 2 vCPU; `t3.xlarge` was rejected on this account as not Free Tier eligible), 40 GB gp3 encrypted, `associate_public_ip_address = true`. Tag the root volume too (`root_block_device { tags = ... }`) so `cost-check.ps1` sees it.
  - IMDSv2 required, hop limit 1 (P10 raises it to 2 so pods can use the node role; see P10).
  - `instance_initiated_shutdown_behavior = "stop"`; variable `use_spot` (default false). With `use_spot = true` the spot request must be
    `persistent` with `instance_interruption_behavior = "stop"`; otherwise a stopped instance can't be started again.
  - `lifecycle { ignore_changes = [ami, user_data] }`: the AMI parameter moves often, and a re-apply must **never** replace the live node mid-session.
  - `depends_on = [aws_ssm_parameter.kubeconfig]`.
- `aws_ssm_parameter.kubeconfig`: SecureString, tier `Intelligent-Tiering`, placeholder value, `lifecycle { ignore_changes = [value] }`.
- `user_data.sh.tftpl` (bash, LF, `set -euxo pipefail`; template vars `region`, `param_name`, pinned versions):
  1. `shutdown -h +240` (dead-man switch: the instance stops after 4 h even if `down.ps1` is forgotten).
  2. `snap wait system seed.loaded` → `snap install aws-cli --classic`; call it as `/snap/bin/aws` (cloud-init's PATH may lack `/snap/bin`).
  3. Download `ecr-credential-provider` from `artifacts.k8s.io/binaries/cloud-provider-aws/<pinned>/linux/amd64/` [verify the exact URL] → check sha256
     → `/var/lib/rancher/credentialprovider/bin/ecr-credential-provider`. Write `/var/lib/rancher/credentialprovider/config.yaml`:
     ```yaml
     apiVersion: kubelet.config.k8s.io/v1
     kind: CredentialProviderConfig
     providers:
     - name: ecr-credential-provider
       matchImages: ["*.dkr.ecr.*.amazonaws.com"]
       defaultCacheDuration: "12h"
       apiVersion: credentialprovider.kubelet.k8s.io/v1
     ```
     This must happen **before** k3s is installed.
  4. `INSTALL_K3S_VERSION=<pinned>` k3s install with `--disable traefik --disable servicelb --write-kubeconfig-mode 600`.
  5. Wait for the node with `until k3s kubectl get nodes --no-headers 2>/dev/null | grep -q ' Ready'; do sleep 3; done`
     (`kubectl wait` fails under `set -e` before the node registers). Write `/etc/rancher/k3s/fleetpulse.yaml` (mode 600) = `k3s.yaml` with the server replaced by `https://127.0.0.1:16443`
     (the k3s cert already includes 127.0.0.1 as a SAN). Upload it with tracing **off**, so the admin key never reaches cloud-init-output.log or the EC2 serial console:
     ```bash
     set +x
     /snap/bin/aws ssm put-parameter --region "${region}" --name "${param_name}" --type SecureString \
       --tier Intelligent-Tiering --overwrite --value file:///etc/rancher/k3s/fleetpulse.yaml >/dev/null
     set -x
     ```
     Never `cat` or `echo` the kubeconfig anywhere in user_data.
  - *Fallback if the credential provider fails:* a CronJob with **`hostNetwork: true`** (pods can't reach IMDS at hop limit 1) that refreshes an ECR `imagePullSecret` every 6 h.
- Scripts (all source `_common.ps1`, see CLAUDE.md quirks):
  - `tunnel.ps1`: starts `aws ssm start-session --target <id> --document-name AWS-StartPortForwardingSession --parameters "portNumber=6443,localPortNumber=16443"` as a background process. Idempotent: a tunnel counts as live only if a **TCP connect to 127.0.0.1:16443** succeeds
    (a dead session process can linger after a stop/start); otherwise kill the stale process and start a new one.
  - `kubeconfig.ps1`: `get-parameter --with-decryption --query Parameter.Value --output text` → `-join "`n"` → write to `$HOME\.kube\fleetpulse.yaml` as **UTF-8 without BOM**.
  - One-shot native calls (terraform, aws, kubectl, helm, git) are wrapped in `Invoke-Native`; **polling** uses `Test-Native` (returns a bool, never throws) and
    **every wait has a timeout** that prints a diagnostic (CLAUDE.md). A failed step stops the script instead of hanging later.
  - `up.ps1` (decides by the non-terminated `Project=fleetpulse` instance, so a re-run never re-applies over a live node):
    1. Fail fast if `$env:TELEGRAM_BOT_TOKEN` or `$env:TELEGRAM_CHAT_ID` is missing.
    2. Look up the instance. Transitional states first: `pending`/`stopping` → `aws ec2 wait instance-running`/`instance-stopped`;
       `shutting-down` → `wait instance-terminated` and treat as none. Then:
       - **none** → `terraform apply`, then wait for the SSM agent and for the parameter's `Version` to be > 1
         (`--query Parameter.Version`; no need to decrypt the kubeconfig while polling). Timeout 10 min; on timeout print the tail of
         `/var/log/cloud-init-output.log` via `ssm send-command`, or `aws ec2 get-console-output --latest` if the SSM agent never registered.
       - **stopped** (dead-man switch fired) → `aws ec2 start-instances` → wait for SSM. The kubeconfig in SSM is still valid.
       - **running** → nothing to create.
    3. **Always** re-arm the dead-man switch: `ssm send-command` `shutdown -c || true; shutdown -h +240`. Poll `get-command-invocation`
       (`Test-Native`, timeout) until `Status=Success`, then print the deadline **as the node reports it** (`USEC=` in `/run/systemd/shutdown/scheduled`)
       (user_data runs only on first boot, and a morning rehearsal must not stop the node during an afternoon demo).
    4. Run `tunnel.ps1` → `kubeconfig.ps1` → `bootstrap.ps1`.
    5. Wait for namespace `monitoring` and the AlertmanagerConfig CRD → `secrets.ps1` → wait for all apps Healthy.
  - `down.ps1`: stop the tunnel → `terraform destroy` → `cost-check.ps1`.
  - `cost-check.ps1`: filtered by tag `Project=fleetpulse`, list non-terminated `describe-instances`, plus `describe-volumes`, `describe-addresses` and `describe-nat-gateways` (not the tagging API, which lists recently terminated resources).

**Done when**
- ⚠️ `up.ps1` (approved) → `kubectl get nodes` shows `Ready` in ≤ 6 min. The SG has zero inbound rules.
- A test pod using an ECR image reaches `Running`.
- ⚠️ `down.ps1` → `cost-check.ps1` prints nothing. Prove teardown once, then up again.

### P5: GitOps bootstrap
**Build**
- `bootstrap.ps1`: `helm upgrade --install argocd` (pinned) with `gitops/platform/argocd-values.yaml`, then `kubectl apply -f gitops/bootstrap/root-app.yaml`.
- `argocd-values.yaml` must contain:
  ```yaml
  configs:
    cm:
      timeout.reconciliation: 60s
      resource.customizations.health.argoproj.io_Application: |
        hs = {status="Progressing", message=""}
        if obj.status ~= nil and obj.status.health ~= nil then
          hs.status = obj.status.health.status
          if obj.status.health.message ~= nil then hs.message = obj.status.health.message end
        end
        return hs
  ```
  Without this health check, sync waves don't wait for child apps (Argo CD ≥ 1.8 has no built-in Application health).
- `gitops/apps/` children, waves: `kube-prometheus-stack` (-1), `argo-rollouts` (0), `data` (1), `fleet` (2).
  kps goes first because the argo-rollouts chart creates a ServiceMonitor, which needs the kps CRDs.
  Platform apps use **multi-source** (chart repo + `ref: values` to this repo, `valueFiles: [$values/gitops/platform/<x>-values.yaml]`). Every child app has:
  ```yaml
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
    syncOptions: [CreateNamespace=true, SkipDryRunOnMissingResource=true, ServerSideApply=true]
  ```
- kps values = §4.10; Argo Rollouts values = §4.10.

**Done when:** after a **fresh** `up.ps1`, all apps are `Synced/Healthy` with no manual sync. `scripts/ui.ps1` port-forwards Argo CD, Grafana, the Rollouts dashboard and the fleet map (`svc/fleet-map` 8080).

### P6: Fleet workloads
**Build**
- `gitops/data/redpanda.yaml`: StatefulSet `redpanda` (1 replica, 5 Gi PVC, memory limit **1Gi** on the 8 GB node; `--memory 768M`, about 160 MiB used under load), Service `redpanda` (9092), headless Service `redpanda-hl`. Args:
  ```
  redpanda start --mode dev-container --smp 1 --memory 768M --reserve-memory 0M
    --kafka-addr internal://0.0.0.0:9092
    --advertise-kafka-addr internal://redpanda.fleet.svc.cluster.local:9092
    --rpc-addr 0.0.0.0:33145 --advertise-rpc-addr redpanda-0.redpanda-hl.fleet.svc.cluster.local:33145
  ```
- `gitops/data/topic-job.yaml`: Job annotated `argocd.argoproj.io/hook: Sync` and `argocd.argoproj.io/hook-delete-policy: BeforeHookCreation`. Script (B = `-X brokers=redpanda.fleet.svc:9092 -X admin.hosts=redpanda.fleet.svc:9644`; rpk defaults the admin API to localhost, so without `admin.hosts` the health loop never ends. The `redpanda` Service must expose port 9644):
  ```
  until rpk cluster health $B | grep -q 'Healthy:.*true'; do sleep 2; done
  rpk cluster config set auto_create_topics_enabled false $B
  rpk topic describe gps.raw $B >/dev/null 2>&1 || rpk topic create gps.raw -p 12 -r 1 $B
  ```
- `gitops/data/valkey.yaml`: Deployment + Service `valkey:6379` (pinned Valkey 8.x image).
- `gitops/fleet/base`:
  - Deployments for simulator, receiver and fleet-map.
  - **Rollout** `processor` (§4.8; add the analysis step in P8).
  - Services, PodMonitor (§4.9) and `processor-release-patch.yaml` (JSON6902, baseline values, §4.8).
  - Requests and limits on every container; liveness and readiness on `/healthz`, **except** processor readiness on `/readyz` with `periodSeconds: 2`
    (the 10 s default adds up to 6 s of hidden canary lag); labels from §4.1.
  - The base Rollout container already has an `env:` list (KAFKA_*, VALKEY_URL), so the JSON6902 `/env/-` append in the release patch is valid.

**Done when**
- `kubectl kustomize gitops/fleet/overlays/k3s` shows the Rollout `processor` with the ECR image, ports, probes, resources and **both** release env vars (each exactly once).
- `rpk topic describe gps.raw` shows **12 partitions**.
- The map shows 50 moving trucks.
- `sum(rate(fleet_points_processed_total[1m]))` ≈ 50 and e2e p95 < 1 s.
- Deleting one processor pod: VehicleSilent does **not** fire **and** e2e p95 stays < 5 s throughout (proves the graceful rebalance; meaningful now that the gauge comes from Valkey).
- Partition spread: record trucks per partition (`rpk topic describe gps.raw -p` plus key counts). The canary owns 3 of 12 partitions; if any
  3-partition share could hold fewer than 8 trucks, raise `VEHICLE_COUNT`. With 6 or fewer trucks the bad release can pass analysis.

### P7: Observability and alerting
**Build**
- Grafana dashboard ConfigMap (namespace `fleet`, label `grafana_dashboard: "1"`), **Fleet Health**:
  - stat panels: active vehicles, `fleet_app_info` version per service, rollout phase;
  - time series: points/s (sent vs received vs processed); e2e p95 **stable vs canary** by `rollouts_pod_template_hash`; device age p95;
  - table: silent vehicles;
  - SLO error budget remaining over 1 h.
- PrometheusRule (§4.6). `secrets.ps1` applies §4.7 from env vars and is idempotent (`kubectl apply`).
- `docs/runbooks/<AlertName>.md` for each of the 4 alerts: meaning, first checks (kubectl + PromQL), mitigation.

**Done when**
- `demo-silence.ps1 -Count 5` → pins grey within ~10 s → **exactly one** Telegram message listing 5 trucks within ~75 s.
- `-Restore` → a resolved message within ~45 s.
- No other alerts reach Telegram while the system is idle (watch for 10 min).
- The dashboard has no empty panels.

### P8: Progressive delivery and auto-rollback
**Build**
- AnalysisTemplate (§4.9) wired into the Rollout's analysis step with arg `canary-hash`.
- `demo-silence.ps1 -Count N | -Restore`: calls the simulator's admin API inside the pod, so no extra port-forward is needed:
  `kubectl -n fleet exec deploy/simulator -- python -c "<urllib POST to http://127.0.0.1:8080/admin/silence or /admin/restore>"`.
  PS 5.1 mangles embedded `"` in native arguments, so the Python passed to `-c` must contain **no double quotes**
  (single-quoted strings, `json.dumps({'count': N}).encode()`).
- `demo-release.ps1 -Good | -Bad`:
  1. `git pull --rebase origin main`.
  2. Rewrite `processor-release-patch.yaml` (§4.8 values). If the file already holds the target values, stop with a clear message
     (`git commit` would exit 1 with nothing to commit).
  3. Commit (`demo: release v1.1.0` / `demo: release v1.2.0-bad`) and push, retrying `pull --rebase` + push up to 3 times (it can race the CI bump).
  4. `kubectl -n argocd annotate application fleet argocd.argoproj.io/refresh=normal --overwrite`.
- `demo-reset.ps1`:
  - Default mode (idempotent, decided by **file contents**, not commit history):
    1. `git pull --rebase`.
    2. If `processor-release-patch.yaml` contains `v1.2.0-bad`: `git revert --no-edit (git log -1 --format=%H -- gitops/fleet/base/processor-release-patch.yaml)` → push → refresh.
       Otherwise skip the revert (a second run is a no-op).
    3. Always: `demo-silence.ps1 -Restore` → wait for Healthy.
    After the revert the template equals the stable ReplicaSet, so Rollouts returns to stable in seconds, with no canary.
  - `-Baseline` mode (before the demo only): write the baseline values; this may run a full canary. If the file already holds them, skip the commit (no-op).
  - **Never** use `reset --hard` or a force-push.

**Done when**
- Good: canary 25 → analysis passes → 50 → 100, Healthy in ≤ 120 s.
- Bad: ~¼ of the pins turn grey, the AnalysisRun `Failed`, the Rollout aborts in ≤ 40 s after the canary is Ready, stable pods keep serving, and `RolloutAborted` reaches Telegram.
  **No** VehicleSilent message is sent during the bad release.
- Overlap check (as in §7 at 0:00): silence 5 trucks **and** ship the good release together → exactly one VehicleSilent message listing all 5 trucks.
  It resolves only after `-Restore`, not when the rollout finishes.
- `demo-reset.ps1` → Healthy in < 1 min, and the alert resolves.

### P9: Demo kit and rehearsal
**Build:** `docs/DEMO.md` (the §7 script with exact commands and expected screens), `docs/MANUAL_STEPS.md` (every manual step to rebuild, tagged YOU / SCRIPT / CHECK), README with the diagram, a backup screen recording, and the §10 Q&A as speaker notes.
**Status 2026-12-04:** offline parts done. Open: 3 live rehearsals (need the user's go-ahead, `TELEGRAM_*` set in the same window as `up.ps1`), backup recording, Telegram phone check.
**Done when:** 3 full rehearsals from `up.ps1` to `down.ps1`; the 5-minute part stays under 5:00; the video is saved.

### P10 (optional): DynamoDB data tier
On-demand table `fleetpulse-positions` (PK `vehicle_id`, SK `ts`, TTL 7 days). The processor batch-writes when `DYNAMODB_ENABLED=true`.
The node role gets `dynamodb:BatchWriteItem` on that table ARN only. Costs cents.
Pods use the node role through IMDS, so P10 sets the IMDS **hop limit to 2** (the extra hop is the pod network). Note that this lets every pod on the node use the node role.

### P11 (later): EKS overlay
`infra/envs/eks` + `gitops/fleet/overlays/eks` (gp3 StorageClass, Pod Identity). Only overlays change, never base.

---

## 7. Live demo script (5:00)
| Time | Say / Do | Command |
|---|---|---|
| −10 min | Env up (dead-man re-armed: check the printed deadline is after the demo), tunnel + UIs open incl. the map, baseline Healthy, phone on screen | `up.ps1`, `ui.ps1`, `demo-reset.ps1 -Baseline` |
| 0:00 | Start **both**: silence 5 trucks and ship the good release. Narrate the map and Grafana: "50 trucks, SLO 99% processed within 5 s" | `demo-silence.ps1 -Count 5`; `demo-release.ps1 -Good` |
| 0:15 | 5 pins turn grey. Argo CD syncs; canary at 25% | `kubectl argo rollouts get rollout processor -n fleet -w` |
| ~1:15 | Phone shows **one** grouped VehicleSilent alert → open the runbook link → restore | `demo-silence.ps1 -Restore` |
| ~1:40 | Good release analysis passed → 100%, version v1.1.0 on the dashboard. Resolved message arrives | — |
| 2:00 | Bad release (slow-dependency regression) | `demo-release.ps1 -Bad` |
| ~2:30 | Canary at 25%; ~¼ of pins turn grey; canary p95 climbs on Grafana | rollout watch |
| ~2:50 | AnalysisRun fails → **auto-abort**; stable pods never stopped; grey pins recover | rollout watch |
| ~3:20 | `RolloutAborted` alert on the phone. "Git is the source of truth" → revert | `demo-reset.ps1` |
| 3:50 | Healthy again in seconds. Show the CI run where Trivy blocked a CRITICAL CVE before it ever reached ECR | browser |
| 4:30 | Close: "the same metrics page humans and gate releases; at-least-once, order-safe writes; zero inbound ports, no static keys; billed by the hour only while up, destroyed after use" | — |
| after | Tear down | `down.ps1` |

Backup: if AWS or Wi-Fi fails, play the recorded video and walk through the repo.

---

## 8. Cost and teardown
| Item | ~Price (ap-southeast-1, on-demand) |
|---|---|
| EC2 m7i-flex.large (8 GB, 2 vCPU) | **[verify] on-demand price in ap-southeast-1 before quoting.** The old ~$0.21/hr figure was for t3.xlarge and no longer applies |
| 40 GB gp3 + public IPv4 | [verify] gp3 and IPv4 rates for the region |
| ECR, S3 state, SSM (Advanced tier only if > 4 KB), Budget | cents per month |
| **Session total** | Use the measured figure in `docs/STATUS.md` → Cost log. Budget: S5 < $10 for the whole build; the Cost Explorer check on 2026-12-04 showed about $0 month-to-date |

Guards:
- Always run `down.ps1`.
- `shutdown -h +240` dead-man switch (a stopped instance only bills EBS).
- $10 Budget alert. It lags 8–24 h, so it is a backstop, not the main control.
- Never create a NAT gateway, load balancer or EKS in this stack.

---

## 9. Known pitfalls (read before debugging)
| Symptom | Cause / fix |
|---|---|
| `user_data` fails silently | CRLF endings → `.gitattributes`; read `/var/log/cloud-init-output.log` through SSM |
| Edited `user_data.sh.tftpl` but the node didn't change | `ignore_changes = [user_data]` (N1) → `down.ps1` then `up.ps1`, or ⚠️ `terraform apply -replace=aws_instance.node` (approval) |
| `terraform plan` errors on `user_data.sh.tftpl` | Bash `${VAR}` must be escaped as `$${VAR}` in a Terraform template; only `region`, `param_name` and the pinned versions are template vars |
| Admin key visible in cloud-init log or EC2 console output | Tracing was on during the upload → `set +x` around `put-parameter`, `--value file://...` (§P4) |
| `up.ps1` hangs waiting for SSM after a day off | Dead-man switch stopped the instance → `up.ps1` must detect `stopped` and start it (§P4) |
| `ImagePullBackOff` from ECR | Credential provider missing, wrong path or wrong role → kubelet logs; fallback CronJob needs `hostNetwork: true` |
| Produce/consume time out, receiver still returns 202 | Redpanda advertised address wrong → check the `--advertise-kafka-addr` args (§P6) |
| Canary gets 0 or all trucks | `gps.raw` auto-created with 1 partition → delete the topic, re-sync the Job, check auto-create is off |
| Good release aborted | Rebalance stall → check cooperative-sticky, `session.timeout.ms`, and that `consumer.close()` runs on SIGTERM |
| `fleet` app "no matches for kind Rollout" | Application health Lua or `retry`/`SkipDryRunOnMissingResource` missing (§P5) |
| PrometheusRule apply fails with x509 | kps admission webhook vs selfHeal → `admissionWebhooks.enabled: false` |
| kps operator pod stuck `ContainerCreating` (secret `kps-admission` not found); waves 1–2 never sync | Webhooks off but operator TLS on → `prometheusOperator.tls.enabled: false` (§4.10) |
| VehicleSilent lists only some trucks, or resolves by itself | The last-seen gauge must come from fleet-map reading Valkey (§4.5), not from processor pods |
| Telegram silent | AlertmanagerConfig missing the `fleetpulse/amcfg` label, wrong namespace, or the rule lacks `team: fleetpulse`; `secrets.ps1` not run after `up` |
| Telegram noisy | Route has no `team` matcher, or the k3s control-plane monitors are not disabled |
| SLO panel/alert empty | `le="5"` vs `"5.0"` → use `le=~"5(\\.0)?"` |
| RolloutAborted never fires | ServiceMonitor not selected, or using `namespace` instead of `exported_namespace` |
| Analysis "inconclusive"/errors on a good release | Canary not scraped yet → keep pause ≥ 20 s, PodMonitor interval 5 s, readiness on `/readyz` |
| Bad release also pages VehicleSilent | `PROCESS_DELAY_MS` too high (lag passes 30 s before the abort) → keep it at 200 (§4.8) |
| Demo waits minutes for sync | Scripts must annotate `argocd.argoproj.io/refresh`; reconciliation 60 s |
| kubectl "connection refused" on 16443 | Tunnel died → re-run `tunnel.ps1` |
| kubectl/kustomize parse errors on Windows-written files | UTF-16 or BOM → write with `UTF8Encoding($false)` (CLAUDE.md) |
| release.yml `ImageTagAlreadyExistsException` | Missing skip-if-exists check |
| Processor pods fail to create after a demo release (no image) | Release patch written as strategic-merge → it must be JSON6902 with a `target` (§4.8) |
| DNS fails in pods (`github.com` unresolvable); metrics-server times out on `10.43.0.1:443` | Pod CIDR overlaps the VPC CIDR (`10.42.0.0/16`) → `--cluster-cidr=10.44.0.0/16`; user_data change needs node replacement (`terraform apply -replace`, approval) |
| Argo CD app stays Progressing on an old sync operation waiting for a hook Job | Clear the stuck operation (`operation: null`), delete the hook Job, hard-refresh (§P5) |
| `release` fails at `AssumeRoleWithWebIdentity` | Repo uses immutable OIDC subject claims → trust must match `repo:<owner>@<id>/<name>@<id>:ref:refs/heads/main` (`ci_oidc_subject`) |
| `RolloutAborted` never fires although the rollout aborted | argo-rollouts 2.43.12 reports `phase="Abort"`; the rule must match `Abort\|Degraded` (§4.6) |
| Topic Job loops on `rpk cluster health` | rpk uses localhost for the admin API → `-X admin.hosts=...:9644` and expose 9644 on the Service (§P6) |
| Scripts fail on git progress output under `$ErrorActionPreference='Stop'` | Native stderr becomes a terminating error → `Invoke-Native`/`Test-Native` relax EAP around the call and still check `$LASTEXITCODE` |

---

## 10. Interview defence (speaker notes)
| Likely question | Answer in one line |
|---|---|
| What does canary weight mean for a Kafka consumer? | Partition share through the consumer group. I made rebalances cheap with cooperative-sticky and a graceful close. At scale I'd canary by fleet cohort or a mirrored consumer group. |
| `vehicle_id` as a Prometheus label at 100k trucks? | Demo only. At scale, silence detection lives in the stream processor's per-vehicle state (aggregated by geo cell), and Prometheus gets aggregates. |
| Why does fleet-map, not the processor, export "last seen"? | Liveness must come from the state store, not from the workers being deployed. Otherwise every rollout or pod restart erases the evidence for the trucks it was handling. |
| Device timestamps, clock skew, store-and-forward backfill? | That's why the SLO and canary use `recv_ts` (stamped at ingest); device age is a separate freshness signal, so backfilled points don't page falsely. |
| Zero data loss? | No. At-least-once with idempotent, ts-guarded writes. Production: RF 3, `acks=all`, `min.insync.replicas=2`, real fsync. |
| Local `terraform apply`, admin kubeconfig in SSM? | Ephemeral personal sandbox. Production: plan/apply in CI through OIDC with approvals, a private API endpoint, short-lived OIDC kube auth. |
| Burn rate 14.4 over 5m/1m? | Windows shrunk for a 5-minute demo; production uses the SRE-workbook pairs 1h/5m (14.4) and 6h/30m (6). |
| Supply chain beyond Trivy? | Next: SBOM (syft), keyless cosign signing in CI through OIDC, Kyverno `verifyImages` at admission. |
| Why HTTP ingest? | The receiver stands in for an MQTT/TCP device gateway; the pipeline after it is the same. |
