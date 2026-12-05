# Bring the demo environment up (BUILD_PLAN P4). COSTS MONEY (~$0.22/hr). Safe to re-run:
# it decides by the live Project=fleetpulse instance and never re-applies over a running node.
param([int]$DeadManMinutes = 240)
. "$PSScriptRoot\_common.ps1"
$started = Get-Date

# 1. Fail fast before anything costs money.
# Fail before anything costs money: alerts must be able to reach Telegram and email.
Import-DotEnv
$alertVars = 'TELEGRAM_BOT_TOKEN', 'TELEGRAM_CHAT_ID', 'ALERT_EMAIL_TO', 'ALERT_SMTP_USER', 'ALERT_SMTP_PASSWORD'
$missing = $alertVars | Where-Object { -not [Environment]::GetEnvironmentVariable($_) }
if ($missing) { throw "set these env vars first: $($missing -join ', ')" }
Assert-K3sStack

function Get-ParamVersion {
    $v = aws ssm get-parameter --name $KubeconfigParam --query Parameter.Version --output text
    if ($LASTEXITCODE -ne 0) { return 0 }
    return [int]("$v".Trim())
}

function Wait-Ssm([string]$Id) {
    Wait-Until -What "SSM agent on $Id" -TimeoutSec 600 -IntervalSec 10 -Condition { Test-SsmOnline $Id } -OnTimeout {
        Write-Host '--- EC2 console output (latest) ---'
        aws ec2 get-console-output --instance-id $Id --latest --query Output --output text | Select-Object -Last 40 | Write-Host
    }
}

# 2. Find the node; let transitional states settle first.
$node = Get-NodeInstance
if ($node) {
    Write-Log "instance $($node.Id) is $($node.State)"
    switch ($node.State) {
        'pending'       { Invoke-Native { aws ec2 wait instance-running --instance-ids $node.Id } }
        'stopping'      { Invoke-Native { aws ec2 wait instance-stopped --instance-ids $node.Id } }
        'shutting-down' { Invoke-Native { aws ec2 wait instance-terminated --instance-ids $node.Id } }
    }
    $node = Get-NodeInstance
}

if (-not $node) {
    Write-Log 'no instance: terraform apply'
    Invoke-Native { terraform "-chdir=$K3sDir" apply -auto-approve "-var-file=$K3sVarFile" }
    $id = ((Invoke-Native { terraform "-chdir=$K3sDir" output -raw instance_id }) -join '').Trim()
    Wait-Ssm $id
    Wait-Until -What 'kubeconfig in SSM (k3s ready)' -TimeoutSec 600 -IntervalSec 10 -Condition { (Get-ParamVersion) -gt 1 } -OnTimeout {
        Write-Host '--- tail of /var/log/cloud-init-output.log ---'
        try { Invoke-NodeShell $id @('tail -n 40 /var/log/cloud-init-output.log') | Write-Host } catch { Write-Host $_ }
    }
} elseif ($node.State -eq 'stopped') {
    $id = $node.Id
    Write-Log "starting stopped instance $id (dead-man switch fired earlier?)"
    Invoke-Native { aws ec2 start-instances --instance-ids $id --query 'StartingInstances[0].CurrentState.Name' --output text }
    Invoke-Native { aws ec2 wait instance-running --instance-ids $id }
    Wait-Ssm $id
} else {
    $id = $node.Id
    Write-Log "instance $id already running"
}

# 3. Always re-arm the dead-man switch (user_data only runs on first boot) and print the node's own deadline.
$out = Invoke-NodeShell $id @(
    'shutdown -c || true',
    "shutdown -h +$DeadManMinutes",
    'sleep 1',
    'grep ^USEC= /run/systemd/shutdown/scheduled | cut -d= -f2'
)
$usec = ($out -split "`n" | Where-Object { $_ -match '^\d+$' } | Select-Object -Last 1)
if (-not $usec) { throw "dead-man switch not armed; node said:`n$out" }
$deadline = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]([int64]$usec / 1000)).LocalDateTime
Write-Host ''
Write-Host ("  Dead-man switch: node stops at {0:HH:mm} local ({1} min). Re-run up.ps1 to extend." -f $deadline, $DeadManMinutes) -ForegroundColor Yellow
Write-Host ''

# 4. Tunnel -> kubeconfig -> Argo CD.
& "$PSScriptRoot\tunnel.ps1"
& "$PSScriptRoot\kubeconfig.ps1"
& "$PSScriptRoot\bootstrap.ps1"

# 5. Alert routing needs the kps CRDs; then wait for every app.
# A CRD that merely exists is not served yet: wait for Established AND for the API to list the kind
# (a fresh CRD showed Established 4 s after creation; applying in between fails with "no matches for kind").
Wait-Until -What 'namespace monitoring + AlertmanagerConfig CRD served' -TimeoutSec 900 -IntervalSec 10 -Condition {
    (Test-Native { kubectl get namespace monitoring }) -and
    (Test-Native { kubectl wait --for=condition=Established --timeout=5s crd/alertmanagerconfigs.monitoring.coreos.com }) -and
    (Test-Native { kubectl -n monitoring get alertmanagerconfigs.monitoring.coreos.com })
} -OnTimeout { kubectl -n argocd get applications }
& "$PSScriptRoot\secrets.ps1"

$script:appTable = @()
Wait-Until -What 'all Argo CD apps Synced/Healthy' -TimeoutSec 1200 -IntervalSec 15 -Condition {
    $rows = @(kubectl -n argocd get applications --no-headers -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status)
    if ($LASTEXITCODE -ne 0) { return $false }
    $script:appTable = $rows
    $bad = @($rows | Where-Object { $_ -notmatch '\sSynced\s+Healthy\s*$' })
    return ($rows.Count -ge 5 -and $bad.Count -eq 0)
} -OnTimeout { $script:appTable | Write-Host }

Write-Log ('environment up in {0:mm\:ss}. Next: scripts/ui.ps1' -f ((Get-Date) - $started))
