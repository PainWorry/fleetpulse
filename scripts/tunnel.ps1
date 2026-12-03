# SSM port-forward 127.0.0.1:16443 -> node:6443. Idempotent: live = a TCP connect succeeds.
param([switch]$Stop)
. "$PSScriptRoot\_common.ps1"
$pidFile = Join-Path $StateDir 'tunnel.pid'

if ($Stop) { Stop-RecordedProcess $pidFile; Write-Log 'tunnel stopped'; return }
if (Test-TunnelPort) { Write-Log "tunnel already live on 127.0.0.1:$TunnelPort"; return }

Stop-RecordedProcess $pidFile   # a dead session process can linger after a stop/start
$node = Get-NodeInstance
if (-not $node -or $node.State -ne 'running') { throw 'no running fleetpulse instance (run up.ps1)' }

$log = Join-Path $StateDir 'tunnel'
$p = Start-Process -FilePath 'aws' -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput "$log.out.log" -RedirectStandardError "$log.err.log" `
    -ArgumentList @('ssm', 'start-session', '--target', $node.Id, '--document-name', 'AWS-StartPortForwardingSession',
                    '--parameters', "portNumber=6443,localPortNumber=$TunnelPort")
Set-Content -Path $pidFile -Value $p.Id -Encoding ascii

Wait-Until -What "tunnel on 127.0.0.1:$TunnelPort" -TimeoutSec 45 -IntervalSec 2 -Condition { Test-TunnelPort } -OnTimeout {
    Get-Content "$log.out.log", "$log.err.log" -ErrorAction SilentlyContinue | Select-Object -Last 20 | Write-Host
    Write-Host 'Is session-manager-plugin installed? (winget install Amazon.SessionManagerPlugin)'
}
