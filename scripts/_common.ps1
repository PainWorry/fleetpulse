# Dot-sourced by every operator script:  . "$PSScriptRoot\_common.ps1"
# Windows PowerShell 5.1. See CLAUDE.md "Environment quirks" before editing.
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
$OutputEncoding = New-Object Text.UTF8Encoding $false   # text piped to native commands (kubectl apply -f -)

$env:AWS_PROFILE = 'fleetpulse'          # personal sandbox only; never the default profile
$env:AWS_REGION = 'ap-southeast-1'
$env:AWS_DEFAULT_REGION = 'ap-southeast-1'
$env:KUBECONFIG = Join-Path $HOME '.kube\fleetpulse.yaml'

$RepoRoot         = Split-Path -Parent $PSScriptRoot
$K3sDir           = Join-Path $RepoRoot 'infra\envs\k3s'
$K3sVarFile       = 'k3s.tfvars'                      # relative to $K3sDir; copy from k3s.example.tfvars
$KubeconfigParam  = '/fleetpulse/k3s/kubeconfig'      # = local.param_name in infra/envs/k3s/main.tf
$TunnelPort       = 16443
$StateDir         = Join-Path $env:LOCALAPPDATA 'fleetpulse'
$ReleasePatchRel  = 'gitops/fleet/base/processor-release-patch.yaml'
$ReleasePatchPath = Join-Path $RepoRoot ($ReleasePatchRel -replace '/', '\')
New-Item -ItemType Directory -Force $StateDir | Out-Null

# One-shot native call: throw on a non-zero exit code. Output flows to the caller.
# Native stderr (git progress, helm notes) must not become a terminating error under EAP=Stop: relax EAP around the call, keep the exit-code check.
function Invoke-Native([scriptblock]$Cmd) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0   # StrictMode: defined even if the command never starts
    try { & $Cmd } finally { $ErrorActionPreference = $prev }
    if ($LASTEXITCODE -ne 0) { throw "native command failed ($LASTEXITCODE): $Cmd" }
}
# Polling: true/false, never throws.
function Test-Native([scriptblock]$Cmd) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $global:LASTEXITCODE = 0
    try { & $Cmd | Out-Null } finally { $ErrorActionPreference = $prev }
    return ($LASTEXITCODE -eq 0)
}

# Load KEY=VALUE lines from the gitignored repo-root .env into this process. A variable already set
# in the terminal wins. Values are never printed. Empty values are skipped, so the fail-fast checks still fire.
function Import-DotEnv([string]$Path = (Join-Path $RepoRoot '.env')) {
    if (-not (Test-Path $Path)) { return }
    $loaded = @()
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $n++
        $l = $line.Trim()
        if (-not $l -or $l.StartsWith('#')) { continue }
        if ($l -notmatch '^([A-Z_][A-Z0-9_]*)\s*=\s*(.*)$') { throw ".env line ${n}: expected KEY=VALUE (content not shown)" }
        $key = $Matches[1]; $val = $Matches[2].Trim()
        if ($val.Length -ge 2 -and (($val[0] -eq "'" -and $val[-1] -eq "'") -or ($val[0] -eq '"' -and $val[-1] -eq '"'))) { $val = $val.Substring(1, $val.Length - 2) }
        if (-not $val -or [Environment]::GetEnvironmentVariable($key)) { continue }
        [Environment]::SetEnvironmentVariable($key, $val, 'Process')
        $loaded += $key
    }
    if ($loaded) { Write-Host ('[{0}] loaded from .env: {1}' -f (Get-Date -Format 'HH:mm:ss'), ($loaded -join ', ')) }
}

function Write-Log([string]$Msg) { Write-Host ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Msg) }

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false))
}

# Every wait has a timeout and a diagnostic.
function Wait-Until {
    param([scriptblock]$Condition, [int]$TimeoutSec, [string]$What, [scriptblock]$OnTimeout = $null, [int]$IntervalSec = 5)
    Write-Log "waiting for $What (timeout $TimeoutSec s)"
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { Write-Log "ok: $What"; return }
        Start-Sleep -Seconds $IntervalSec
    }
    if ($OnTimeout) { & $OnTimeout }
    throw "timed out after $TimeoutSec s waiting for: $What"
}

# The non-terminated Project=fleetpulse node: @{Id; State} or $null.
function Get-NodeInstance {
    $out = Invoke-Native { aws ec2 describe-instances --filters 'Name=tag:Project,Values=fleetpulse' 'Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down' --query 'Reservations[].Instances[].[InstanceId,State.Name]' --output text }
    $rows = @($out | Where-Object { $_ -and $_.Trim() })
    if ($rows.Count -eq 0) { return $null }
    if ($rows.Count -gt 1) { throw "more than one fleetpulse instance found:`n$($rows -join "`n")" }
    $p = $rows[0].Trim() -split '\s+'
    return @{ Id = $p[0]; State = $p[1] }
}

function Test-SsmOnline([string]$InstanceId) {
    $s = aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$InstanceId" --query 'InstanceInformationList[0].PingStatus' --output text
    return ($LASTEXITCODE -eq 0 -and "$s".Trim() -eq 'Online')
}

# Run shell commands on the node via SSM Run Command; returns stdout. JSON goes through a file
# because PS 5.1 mangles double quotes in native arguments.
function Invoke-NodeShell([string]$InstanceId, [string[]]$Commands, [int]$TimeoutSec = 120) {
    $tmp = Join-Path $StateDir 'ssm-params.json'
    Write-Utf8NoBom $tmp (@{ commands = $Commands } | ConvertTo-Json -Compress)
    $cid = (Invoke-Native { aws ssm send-command --instance-ids $InstanceId --document-name AWS-RunShellScript --parameters "file://$tmp" --query Command.CommandId --output text }) -join ''
    $cid = $cid.Trim()
    $script:nodeShellStatus = ''
    Wait-Until -What "SSM command $cid" -TimeoutSec $TimeoutSec -IntervalSec 3 -Condition {
        $s = aws ssm get-command-invocation --command-id $cid --instance-id $InstanceId --query Status --output text
        if ($LASTEXITCODE -ne 0) { return $false }   # InvocationDoesNotExist right after send
        $script:nodeShellStatus = "$s".Trim()
        return ($script:nodeShellStatus -in @('Success', 'Failed', 'Cancelled', 'TimedOut'))
    }
    $stdout = (Invoke-Native { aws ssm get-command-invocation --command-id $cid --instance-id $InstanceId --query StandardOutputContent --output text }) -join "`n"
    if ($script:nodeShellStatus -ne 'Success') { throw "SSM command ended $($script:nodeShellStatus):`n$stdout" }
    return $stdout
}

function Test-TunnelPort {
    $c = New-Object Net.Sockets.TcpClient
    try {
        $iar = $c.BeginConnect('127.0.0.1', $TunnelPort, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(1000)) { return $false }
        $c.EndConnect($iar); return $true
    } catch { return $false } finally { $c.Close() }
}

# Kill processes recorded in a pid file, plus their children (aws.exe -> session-manager-plugin.exe).
function Stop-RecordedProcess([string]$PidFile) {
    if (-not (Test-Path $PidFile)) { return }
    foreach ($procId in (Get-Content $PidFile | Where-Object { $_ -match '^\d+$' })) {
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$procId" | ForEach-Object {
            try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch { $null = $_ }
        }
        try { Stop-Process -Id ([int]$procId) -Force -ErrorAction Stop } catch { $null = $_ }
    }
    Remove-Item $PidFile -Force
}

function Assert-K3sStack {
    if (-not (Test-Path (Join-Path $K3sDir $K3sVarFile))) { throw "missing $K3sDir\$K3sVarFile (copy k3s.example.tfvars and pin the versions)" }
    if (-not (Test-Path (Join-Path $K3sDir '.terraform'))) { throw "run first: terraform -chdir=infra/envs/k3s init -backend-config=`"bucket=<state_bucket>`"" }
}

function Assert-MainBranch {
    $b = ((Invoke-Native { git -C $RepoRoot rev-parse --abbrev-ref HEAD }) -join '').Trim()
    if ($b -ne 'main') { throw "demo scripts run on branch main (current: $b)" }
}

# Rewrite the JSON6902 release patch (§4.8). Returns $false if it already holds these values.
function Set-ReleasePatch([string]$Version, [string]$DelayMs) {
    $text = "- {op: add, path: /spec/template/spec/containers/0/env/-, value: {name: APP_VERSION, value: $Version}}`n" +
            "- {op: add, path: /spec/template/spec/containers/0/env/-, value: {name: PROCESS_DELAY_MS, value: `"$DelayMs`"}}`n"
    $current = ([IO.File]::ReadAllText($ReleasePatchPath)) -replace "`r`n", "`n"
    if ($current -eq $text) { return $false }
    Write-Utf8NoBom $ReleasePatchPath $text
    return $true
}

# git push with up to 3 pull --rebase retries (races the CI image-bump commit).
function Push-Main {
    for ($i = 1; $i -le 3; $i++) {
        if (Test-Native { git -C $RepoRoot push origin HEAD:main }) { Write-Log 'pushed'; return }
        Write-Log "push rejected (attempt $i/3); rebasing"
        Invoke-Native { git -C $RepoRoot pull --rebase origin main }
    }
    throw 'git push failed 3 times'
}

function Request-FleetRefresh {
    Invoke-Native { kubectl -n argocd annotate application fleet argocd.argoproj.io/refresh=normal --overwrite }
}
