# RolloutAborted (critical)

**Meaning:** the canary analysis for `processor` failed (e2e p95 for the canary pods ≥ 5 s, or no data), so Argo Rollouts
scaled the canary down. **The stable version is still serving**; customers are mostly unaffected. The cluster now differs
from Git, which still asks for the bad version, so Argo CD shows the Rollout as Degraded until Git is fixed.

## First checks
```powershell
kubectl argo rollouts get rollout processor -n fleet
kubectl -n fleet get analysisrun --sort-by=.metadata.creationTimestamp
kubectl -n fleet describe analysisrun <latest>        # which metric failed, and the measured values
git log -3 --oneline -- gitops/fleet/base/            # what changed
```
PromQL (canary vs stable):
```promql
histogram_quantile(0.95, sum by (le, rollouts_pod_template_hash) (rate(fleet_e2e_latency_seconds_bucket{namespace="fleet"}[1m])))
```

## Mitigation
Git is the source of truth: **revert the release commit**, don't patch the cluster.
```powershell
scripts/demo-reset.ps1      # git revert of the bad release -> push -> Argo CD refresh -> Healthy without a new canary
```
Then fix the change and ship it again as a new release. Do not `kubectl argo rollouts retry` the same bad version.
