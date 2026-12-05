# Port-forward the demo UIs through the tunnel. Safe to re-run (restarts the forwards).
param([switch]$Stop, [ValidateSet('argocd', 'grafana')][string]$AdminPassword)
. "$PSScriptRoot\_common.ps1"
$pidFile = Join-Path $StateDir 'ui.pid'
Stop-RecordedProcess $pidFile
if ($Stop) { Write-Log 'UI port-forwards stopped'; return }
if (-not (Test-TunnelPort)) { & "$PSScriptRoot\tunnel.ps1" }

$forwards = @(
    @{ Name = 'Argo CD';            Ns = 'argocd';        Svc = 'svc/argocd-server';           Ports = '8081:80';     Url = 'http://localhost:8081' },
    @{ Name = 'Grafana';            Ns = 'monitoring';    Svc = 'svc/kps-grafana';             Ports = '3000:80';     Url = 'http://localhost:3000/d/fleet-health' },
    @{ Name = 'Rollouts dashboard'; Ns = 'argo-rollouts'; Svc = 'svc/argo-rollouts-dashboard'; Ports = '3100:3100';   Url = 'http://localhost:3100/rollouts/fleet' },
    @{ Name = 'Fleet map';          Ns = 'fleet';         Svc = 'svc/fleet-map';               Ports = '8080:8080';   Url = 'http://localhost:8080' }
)
$pids = @()
foreach ($f in $forwards) {
    $log = Join-Path $StateDir ('pf-' + ($f.Svc -replace '^svc/', '') + '.log')
    $p = Start-Process -FilePath 'kubectl' -PassThru -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError "$log.err" `
        -ArgumentList @('-n', $f.Ns, 'port-forward', $f.Svc, $f.Ports)
    $pids += $p.Id
}
Set-Content -Path $pidFile -Value $pids -Encoding ascii
Start-Sleep -Seconds 3
foreach ($f in $forwards) { Write-Host ('  {0,-20} {1}' -f $f.Name, $f.Url) }
Write-Host '  No login needed: Argo CD and Grafana open read-only for viewers.'
if (-not $AdminPassword) { Write-Host '  Admin login (not needed for the demo): ui.ps1 -AdminPassword argocd|grafana' }

# Admin password -> clipboard only (never printed; the screen may be shared).
if ($AdminPassword) {
    $src = @{ argocd = @('argocd', 'argocd-initial-admin-secret', 'password'); grafana = @('monitoring', 'grafana-admin', 'admin-password') }[$AdminPassword]
    $b64 = kubectl -n $src[0] get secret $src[1] -o "jsonpath={.data.$($src[2])}"
    if ($LASTEXITCODE -ne 0 -or -not $b64) { throw "secret $($src[0])/$($src[1]) not found" }
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$b64".Trim())) | Set-Clipboard
    Write-Host "  $AdminPassword user admin; password copied to the clipboard"
}
