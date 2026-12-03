# TelemetryFreshnessSLOBurn (critical)

**SLO:** 99 % of GPS points are stored within 5 s of being received (`now - recv_ts`, receiver clock, so device clock skew
and store-and-forward backfill don't count against us).
**Meaning:** the error budget is burning faster than 14.4× on both the 5 m and 1 m windows. At that rate a 30-day budget
is gone in about 2 days. (Production windows would be 1 h / 5 m; the demo shrinks them so the alert fires in minutes.)

## First checks
```promql
histogram_quantile(0.95, sum by (le, rollouts_pod_template_hash) (rate(fleet_e2e_latency_seconds_bucket{namespace="fleet"}[1m])))
sum(rate(fleet_points_processed_total{namespace="fleet"}[1m])) / sum(rate(fleet_points_received_total{namespace="fleet"}[1m]))
sum(rate(fleet_processing_errors_total{namespace="fleet"}[1m]))
```
- One `rollouts_pod_template_hash` much slower than the other → a canary is slow. Argo Rollouts should already be aborting it.
- All hashes slow → shared cause: Redpanda, Valkey, node CPU/memory (`kubectl top pods -n fleet`, `kubectl top nodes`).

```powershell
kubectl argo rollouts get rollout processor -n fleet
kubectl -n fleet get pods -o wide
kubectl -n fleet logs -l app.kubernetes.io/name=processor --tail 30
```

## Mitigation
- Bad release → `kubectl argo rollouts abort processor -n fleet`, then revert in Git (`scripts/demo-reset.ps1`).
- Under-provisioned → scale the processor up to at most 12 replicas (one per partition) by changing `replicas` in Git.
- Data tier → restart Valkey or Redpanda (see [IngestStopped](IngestStopped.md)).
