# IngestStopped (critical)

**Meaning:** the receiver accepted no GPS points for 3 minutes, or its metric is missing entirely. Every vehicle will go silent.

## First checks
```powershell
kubectl -n fleet get pods -l app.kubernetes.io/name=receiver
kubectl -n fleet logs deploy/receiver --tail 50
kubectl -n fleet logs deploy/simulator --tail 20     # is anything sending?
kubectl -n fleet get pods redpanda-0                 # receiver can't produce if the broker is down
kubectl -n monitoring get podmonitor,servicemonitor -A | Select-String fleet   # absent() = maybe scrape, not traffic
```
PromQL:
```promql
sum(rate(fleet_points_sent_total{namespace="fleet"}[1m]))       # senders still sending?
sum(rate(fleet_ingest_rejected_total{namespace="fleet"}[1m]))    # rejecting everything (validation)?
up{namespace="fleet", pod=~"receiver.*"}                         # scraped at all?
```

## Mitigation
- Receiver crash-looping → logs, then `kubectl -n fleet rollout restart deploy/receiver`; if a recent image bump caused it,
  revert the bump commit in Git (Argo CD syncs the previous tag).
- Broker down → `kubectl -n fleet delete pod redpanda-0` (StatefulSet recreates it; the PVC keeps the data).
- Senders stopped (simulator / devices) → not a receiver problem; check the sender side.
- Metric missing but traffic flows → fix scraping (PodMonitor label `fleetpulse/scrape: "true"`).
