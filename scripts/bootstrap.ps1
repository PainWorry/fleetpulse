# P5: install Argo CD (pinned chart) and the root app-of-apps. Safe to re-run.
. "$PSScriptRoot\_common.ps1"
$ArgoCdChartVersion = '10.20.4'   # argo/argo-cd chart; record in docs/STATUS.md -> Pinned versions

# Refuse to bootstrap with placeholders: Argo CD would sync a repo/chart that doesn't exist.
$hits = @(Get-ChildItem -Recurse -File (Join-Path $RepoRoot 'gitops') |
          Select-String -SimpleMatch -Pattern 'PIN-ME', 'github.com/OWNER/')
if ($ArgoCdChartVersion -eq 'PIN-ME' -or $hits.Count -gt 0) {
    $hits | ForEach-Object { Write-Host ('  {0}:{1}: {2}' -f $_.Path.Substring($RepoRoot.Length + 1), $_.LineNumber, $_.Line.Trim()) }
    if ($ArgoCdChartVersion -eq 'PIN-ME') { Write-Host '  scripts/bootstrap.ps1: $ArgoCdChartVersion' }
    throw 'placeholders remain (PIN-ME / OWNER): pin versions and set the repo owner first'
}

Wait-Until -What 'Kubernetes API via the tunnel' -TimeoutSec 180 -Condition { Test-Native { kubectl get --raw /readyz } }

$values = Join-Path $RepoRoot 'gitops\platform\argocd-values.yaml'
Invoke-Native { helm repo add argo https://argoproj.github.io/argo-helm --force-update }
Invoke-Native { helm upgrade --install argocd argo/argo-cd --version $ArgoCdChartVersion --namespace argocd --create-namespace -f $values --wait --timeout 10m }
Invoke-Native { kubectl apply -f (Join-Path $RepoRoot 'gitops\bootstrap\root-app.yaml') }
Write-Log 'Argo CD installed; root app applied'
