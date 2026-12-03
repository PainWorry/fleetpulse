# Ship a demo release by editing ONLY processor-release-patch.yaml (§4.8). PUSHES TO GIT.
#   -Good : v1.1.0, delay 0     -> canary passes analysis, promotes
#   -Bad  : v1.2.0-bad, delay 200 -> canary analysis fails, Rollouts aborts
param([switch]$Good, [switch]$Bad)
. "$PSScriptRoot\_common.ps1"
if ($Good -eq $Bad) { throw 'pass exactly one of -Good or -Bad' }
if ($Good) { $ver = 'v1.1.0'; $delay = '0' } else { $ver = 'v1.2.0-bad'; $delay = '200' }

Assert-MainBranch
Invoke-Native { git -C $RepoRoot pull --rebase origin main }
if (-not (Set-ReleasePatch $ver $delay)) {
    Write-Log "release patch already at $ver; nothing to commit (run demo-reset.ps1 first?)"
    return
}
Invoke-Native { git -C $RepoRoot commit -m "demo: release $ver" '--' $ReleasePatchRel }
Push-Main
Request-FleetRefresh
Write-Log "released $ver. Watch: kubectl argo rollouts get rollout processor -n fleet -w"
