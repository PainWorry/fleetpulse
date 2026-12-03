# VehicleSilent (warning)

**Meaning:** no position has been stored for a vehicle for more than 30 s. The signal comes from Valkey (`fleet-map` exports
`fleet_vehicle_last_seen_timestamp_seconds`), so it measures the whole pipeline, not one service.

**Is it the truck or the platform?**
- A few vehicles silent while the rest are fresh → most likely the devices (coverage, power, a modem). In the demo this is
  `demo-silence.ps1`.
- Many vehicles silent at once → the platform. Look at `IngestStopped` and `TelemetryFreshnessSLOBurn` too.

## First checks
```powershell
kubectl -n fleet get pods
kubectl -n fleet logs deploy/simulator --tail 20      # demo: "silenced [...]"
kubectl argo rollouts get rollout processor -n fleet  # a canary in progress?
```
PromQL:
```promql
time() - max by (vehicle_id) (fleet_vehicle_last_seen_timestamp_seconds{namespace="fleet"}) > 30   # who
sum(rate(fleet_points_received_total{namespace="fleet"}[1m]))                                      # still ingesting?
sum(rate(fleet_points_processed_total{namespace="fleet"}[1m]))                                     # still processing?
```

## Mitigation
- Device-side (only some trucks): open a ticket for the field team; no platform action. Demo: `scripts/demo-silence.ps1 -Restore`.
- Received but not processed: processor problem. Check its logs and the rollout; if a release is in progress, abort it
  (`kubectl argo rollouts abort processor -n fleet`) and revert in Git (`scripts/demo-reset.ps1`).
- Not received at all: follow [IngestStopped](IngestStopped.md).
