# Return the demo to a clean state. PUSHES TO GIT. Never reset --hard, never force-push.
#   default   : revert the bad release if Git still holds it (decided by file contents), restore trucks, wait Healthy.
#   -Baseline : (before the demo only) write v1.0.0 / 0; may run a full canary. No-op if already baseline.
param([switch]$Baseline)
. "$PSScriptRoot\_common.ps1"

Assert-MainBranch
Invoke-Native { git -C $RepoRoot pull --rebase origin main }

if ($Baseline) {
    if (Set-ReleasePatch 'v1.0.0' '0') {
        Invoke-Native { git -C $RepoRoot commit -m 'demo: baseline v1.0.0' '--' $ReleasePatchRel }
        Push-Main
        Request-FleetRefresh
    } else {
        Write-Log 'release patch already at baseline; nothing to commit'
    }
} elseif ([IO.File]::ReadAllText($ReleasePatchPath) -match 'v1\.2\.0-bad') {
    $sha = ((Invoke-Native { git -C $RepoRoot log -1 --format=%H '--' $ReleasePatchRel }) -join '').Trim()
    Write-Log "reverting $sha (bad release)"
    Invoke-Native { git -C $RepoRoot revert --no-edit $sha }
    Push-Main
    Request-FleetRefresh
} else {
    Write-Log 'no bad release in Git; skipping revert'
}

& "$PSScriptRoot\demo-silence.ps1" -Restore

$timeout = 60
if ($Baseline) { $timeout = 240 }
Wait-Until -What 'Rollout processor Healthy' -TimeoutSec $timeout -IntervalSec 3 -Condition {
    $phase = kubectl -n fleet get rollout processor -o 'jsonpath={.status.phase}'
    return ($LASTEXITCODE -eq 0 -and "$phase".Trim() -eq 'Healthy')
} -OnTimeout { kubectl -n fleet get rollout processor; kubectl -n fleet get analysisrun }
