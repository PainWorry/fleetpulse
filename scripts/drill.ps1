# BUILD_PLAN 4.7a: Drill console. A local web page with buttons for the demo drill.
# Serves http://localhost:8090 (laptop only). Every API call needs the token printed at start.
# Buttons call the existing scripts (demo-silence, demo-release, demo-reset), so the logic stays in one place.
# Use Windows PowerShell 5.1. Keep this file ASCII only.
param([int]$Port = 8090, [switch]$NoBrowser)
. "$PSScriptRoot\_common.ps1"

$projectRoot = Split-Path -Parent $PSScriptRoot
$logDir = Join-Path $projectRoot 'artifacts\drill'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$token = [guid]::NewGuid().ToString('N')
$script:busy = $false
$script:current = $null
$script:currentName = ''
$script:lastSummary = 'Idle. Press a button to start.'
$script:lastOutFile = ''
$script:lastErrFile = ''

# Push actions change Git (main) and need confirmation. Silence actions only change the fleet simulator.
$actions = @{
    silence = @{ Label = 'Silence 5 trucks';   Script = 'demo-silence.ps1'; ScriptArgs = @('-Count', '5'); Push = $false; Done = 'Trucks stopped sending positions. Case 1 should fire in about 1 minute.' }
    restore = @{ Label = 'Restore trucks';     Script = 'demo-silence.ps1'; ScriptArgs = @('-Restore');    Push = $false; Done = 'Trucks are sending positions again.' }
    good    = @{ Label = 'Ship good release';  Script = 'demo-release.ps1'; ScriptArgs = @('-Good');       Push = $true;  Done = 'Good release pushed to main. It should finish without alerts.' }
    bad     = @{ Label = 'Ship bad release';   Script = 'demo-release.ps1'; ScriptArgs = @('-Bad');        Push = $true;  Done = 'Slow release pushed to main. Watch the rollouts dashboard; it should abort by itself.' }
    reset   = @{ Label = 'Reset to last good'; Script = 'demo-reset.ps1';   ScriptArgs = @();               Push = $true;  Done = 'Main reset to the last good version.' }
}

function Get-RolloutPhase {
    $out = & kubectl -n fleet get rollout processor -o jsonpath='{.status.phase}'
    if ($LASTEXITCODE -ne 0) { return 'unknown' }
    return ($out -join '').Trim()
}

function Get-Status {
    # Short timeout so a closed tunnel shows "not reachable" instead of hanging the page.
    $reachable = Test-Native { kubectl --request-timeout=5s get ns fleet }
    $phase = 'unknown'
    if ($reachable) { $phase = Get-RolloutPhase }
    return @{
        clusterReachable = $reachable
        rolloutPhase     = $phase
        busy             = $script:busy
        currentAction    = $script:currentName
        summary          = $script:lastSummary
    }
}

function Start-DrillAction([string]$Name) {
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $spec = $actions[$Name]
    $script:lastOutFile = Join-Path $logDir "$stamp-$Name.out.txt"
    $script:lastErrFile = Join-Path $logDir "$stamp-$Name.err.txt"
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot $spec.Script)) + $spec.ScriptArgs
    $script:current = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WorkingDirectory $projectRoot `
        -WindowStyle Hidden -PassThru -RedirectStandardOutput $script:lastOutFile -RedirectStandardError $script:lastErrFile
    $null = $script:current.Handle   # PS 5.1: without reading Handle now, ExitCode is $null after exit and every action shows "Failed"
    $script:currentName = $Name
    $script:busy = $true
    $script:lastSummary = "Running: $($spec.Label). Wait for it to finish."
}

# Called on every request. Sets the summary once the child process has exited.
function Update-DrillAction {
    if (-not $script:busy -or -not $script:current) { return }
    if (-not $script:current.HasExited) { return }
    $spec = $actions[$script:currentName]
    if ($script:current.ExitCode -eq 0) {
        $script:lastSummary = "Done. $($spec.Done)"
    } else {
        $script:lastSummary = "Failed: $($spec.Label). Read the raw output below for the reason."
    }
    $script:busy = $false
    $script:current = $null
}

function Get-RawLog {
    $parts = @()
    foreach ($f in @($script:lastOutFile, $script:lastErrFile)) {
        if ($f -and (Test-Path $f)) {
            try { $parts += (Get-Content -Raw -Path $f) } catch { }
        }
    }
    $text = ($parts -join "`n")
    if ($text.Length -gt 6000) { $text = $text.Substring($text.Length - 6000) }
    return $text
}

# Test alert: sends one synthetic alert straight to Alertmanager. The fleet is not touched.
# Needs a short port-forward to Alertmanager (service kps-alertmanager, port 9093).
function Send-TestAlert {
    $pf = Start-Process -FilePath 'kubectl' -ArgumentList @('-n', 'monitoring', 'port-forward', 'svc/kps-alertmanager', '19093:9093') -WindowStyle Hidden -PassThru
    try {
        Wait-Until {
            try { $null -ne (Invoke-RestMethod -Uri 'http://127.0.0.1:19093/-/ready' -TimeoutSec 2) } catch { $false }
        } -TimeoutSec 30 -What 'Alertmanager port-forward'
        $now = [DateTime]::UtcNow
        $alert = @{
            labels      = @{ alertname = 'DrillTestAlert'; team = 'fleetpulse'; severity = 'warning'; namespace = 'fleet' }
            annotations = @{
                summary     = 'Drill test alert. No truck is affected and nothing in the fleet changed.'
                impact      = 'None. This message only proves that Telegram and email deliver.'
                next_step   = 'No action needed. Confirm that both channels received it.'
                dashboard_url = 'http://localhost:3000/d/fleet-health'
                runbook_url = 'https://github.com/PainWorry/fleetpulse/blob/main/docs/DEMO.md'
            }
            startsAt    = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
            endsAt      = $now.AddMinutes(2).ToString('yyyy-MM-ddTHH:mm:ssZ')
        }
        $json = ConvertTo-Json -InputObject @($alert) -Depth 5
        Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:19093/api/v2/alerts' -ContentType 'application/json' -Body $json | Out-Null
    } finally {
        if (-not $pf.HasExited) { Stop-Process -Id $pf.Id -Force }
    }
}

function Send-Response($Ctx, [int]$Code, [string]$Type, [string]$Body) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
    $Ctx.Response.StatusCode = $Code
    $Ctx.Response.ContentType = $Type
    $Ctx.Response.ContentLength64 = $bytes.Length
    $Ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Ctx.Response.OutputStream.Close()
}

function Send-Json($Ctx, [int]$Code, $Obj) {
    Send-Response $Ctx $Code 'application/json; charset=utf-8' (ConvertTo-Json -InputObject $Obj -Depth 5)
}

function Handle-Request($Ctx) {
    $req = $Ctx.Request
    $path = $req.Url.AbsolutePath

    if ($path -eq '/') {
        if ($req.QueryString['t'] -ne $token) {
            Send-Response $Ctx 403 'text/plain; charset=utf-8' 'Forbidden. Open the link printed in the drill window.'
            return
        }
        Send-Response $Ctx 200 'text/html; charset=utf-8' $script:Page
        return
    }

    if ($req.Headers['X-Drill-Token'] -ne $token) { Send-Json $Ctx 403 @{ error = 'bad token' }; return }

    Update-DrillAction
    switch ("$($req.HttpMethod) $path") {
        'GET /api/status' { Send-Json $Ctx 200 (Get-Status) }
        'GET /api/log'    { Send-Json $Ctx 200 @{ log = (Get-RawLog) } }
        'POST /api/action' {
            $reader = New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)
            $body = $reader.ReadToEnd() | ConvertFrom-Json
            $name = [string]$body.action
            if ($script:busy) { Send-Json $Ctx 409 @{ error = 'Another action is still running. Wait for it to finish.' }; return }
            if ($name -eq 'testalert') {
                $script:busy = $true
                $script:currentName = 'testalert'
                try {
                    Send-TestAlert
                    $script:lastSummary = 'Test alert sent. Check Telegram and email within about 30 seconds.'
                    Send-Json $Ctx 200 @{ ok = $true }
                } finally {
                    $script:busy = $false
                }
                return
            }
            if (-not $actions.ContainsKey($name)) { Send-Json $Ctx 400 @{ error = "unknown action: $name" }; return }
            $confirmed = ($body.PSObject.Properties.Name -contains 'confirmed') -and ($body.confirmed -eq $true)
            if ($actions[$name].Push -and -not $confirmed) {
                Send-Json $Ctx 400 @{ error = 'This action pushes to main. Confirm first.' }
                return
            }
            Start-DrillAction $name
            Send-Json $Ctx 202 @{ started = $name }
        }
        default { Send-Json $Ctx 404 @{ error = 'not found' } }
    }
}

$script:Page = @'
<!doctype html>
<html><head><meta charset="utf-8"><title>FleetPulse drill console</title>
<style>
body{font-family:"Segoe UI",Arial,sans-serif;margin:24px;max-width:760px;color:#111}
h1{font-size:20px;margin:0 0 4px}
.sub{color:#555;margin-bottom:16px}
.strip{display:flex;gap:12px;flex-wrap:wrap;margin-bottom:8px}
.tile{border:1px solid #ccc;border-radius:6px;padding:8px 12px;min-width:170px}
.tile b{display:block;font-size:12px;color:#555;font-weight:normal}
.case{margin:16px 0 6px;font-weight:600}
button{margin:4px 8px 4px 0;padding:8px 14px;font-size:14px;cursor:pointer}
button:disabled{opacity:.4;cursor:default}
#log{white-space:pre-wrap;background:#f6f6f6;border:1px solid #ddd;border-radius:6px;padding:10px;min-height:48px;font-size:14px;margin-top:16px}
details{margin-top:8px;font-size:12px;color:#444}
pre{white-space:pre-wrap}
a{margin-right:14px}
</style></head><body>
<h1>FleetPulse drill console</h1>
<div class="sub">Runs on this laptop only. One step at a time: each button waits until its step finishes.</div>
<div class="strip">
 <div class="tile"><b>Cluster</b><span id="cluster">checking...</span></div>
 <div class="tile"><b>Rollout processor</b><span id="phase">-</span></div>
 <div class="tile"><b>Current action</b><span id="current">idle</span></div>
</div>
<div class="case">Case 1: trucks go silent</div>
<button data-a="silence">Silence 5 trucks</button>
<button data-a="restore">Restore trucks</button>
<div class="case">Case 2: bad release</div>
<button data-a="good" data-push="1">Ship good release</button>
<button data-a="bad" data-push="1">Ship bad release</button>
<button data-a="reset" data-push="1">Reset to last good</button>
<div class="case">Check before the demo</div>
<button data-a="testalert">Send test alert</button>
<div class="case">Dashboards (need ui.ps1 running)</div>
<a href="http://localhost:3000/d/fleet-health" target="_blank">Grafana</a>
<a href="http://localhost:3100/rollouts/fleet" target="_blank">Rollouts</a>
<a href="http://localhost:8081" target="_blank">Argo CD</a>
<a href="http://localhost:8080" target="_blank">Fleet map</a>
<div id="log">Connecting...</div>
<details><summary>Raw output</summary><pre id="raw"></pre></details>
<script>
const token = new URLSearchParams(location.search).get('t') || '';
const buttons = Array.from(document.querySelectorAll('button[data-a]'));
const $ = id => document.getElementById(id);
async function api(path, method, body) {
  const r = await fetch(path, {
    method: method || 'GET',
    headers: {'X-Drill-Token': token, 'Content-Type': 'application/json'},
    body: body ? JSON.stringify(body) : undefined
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || ('HTTP ' + r.status));
  return j;
}
function setButtons(disabled) { buttons.forEach(b => b.disabled = disabled); }
async function refresh() {
  try {
    const s = await api('/api/status');
    $('cluster').textContent = s.clusterReachable ? 'reachable' : 'not reachable (run up.ps1, then ui.ps1)';
    $('phase').textContent = s.rolloutPhase;
    $('current').textContent = s.busy ? 'running: ' + s.currentAction : 'idle';
    $('log').textContent = s.summary;
    setButtons(s.busy);
    const l = await api('/api/log');
    $('raw').textContent = l.log;
  } catch (e) {
    $('log').textContent = 'Lost the connection to the drill window: ' + e.message;
  }
}
buttons.forEach(b => b.addEventListener('click', async () => {
  const pushes = !!b.dataset.push;
  if (pushes && !confirm('This pushes a commit to main. Continue?')) return;
  setButtons(true);
  try {
    await api('/api/action', 'POST', {action: b.dataset.a, confirmed: pushes});
  } catch (e) {
    $('log').textContent = 'Not started: ' + e.message;
    setButtons(false);
    return;
  }
  refresh();
}));
refresh();
setInterval(refresh, 3000);
</script>
</body></html>
'@

$prefix = "http://localhost:$Port/"
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add($prefix)
$listener.Start()
$url = "${prefix}?t=$token"
Write-Log "Drill console: $url"
Write-Log 'Keep this window open. Press Ctrl+C to stop.'
if (-not $NoBrowser) { try { Start-Process $url } catch { } }
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        try {
            Handle-Request $ctx
        } catch {
            try { Send-Response $ctx 500 'application/json; charset=utf-8' (ConvertTo-Json @{ error = $_.Exception.Message }) } catch { }
        }
    }
} finally {
    $listener.Stop()
    $listener.Close()
}
