# Port-forward the demo UIs through the tunnel. Safe to re-run (restarts the forwards).
param([switch]$Stop)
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

# Argo CD admin password -> clipboard (not printed, the screen may be shared).
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o 'jsonpath={.data.password}'
if ($LASTEXITCODE -eq 0 -and $b64) {
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("$b64".Trim())) | Set-Clipboard
    Write-Host '  Argo CD user admin; password copied to the clipboard'
}
Write-Host '  Grafana user admin; password: kubectl -n monitoring get secret kps-grafana -o jsonpath={.data.admin-password}  (base64)'
