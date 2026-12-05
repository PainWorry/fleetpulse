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
<html lang="en"><head><meta charset="utf-8"><title>FleetPulse drill console</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Barlow+Condensed:wght@500;600;700&family=Barlow:wght@400;500;600&display=swap">
<style>
:root{--asphalt:#22282e;--asphalt-2:#4a535b;--survey:#e9ecee;--paper:#f7f8f9;--rule:#cfd5da;--live:#0b7a5c;--lane:#f2c230;--alarm:#b3261e;
 --cond:"Barlow Condensed","Arial Narrow","Segoe UI",sans-serif;--body:"Barlow","Segoe UI",Arial,sans-serif}
*{box-sizing:border-box}
body{margin:0;background:var(--survey);color:var(--asphalt);font:15px/1.45 var(--body)}
main{max-width:820px;margin:0 auto;padding:28px 24px 40px}
h1{margin:0;font:700 30px/1 var(--cond)}
.sub{margin:6px 0 22px;color:var(--asphalt-2);max-width:60ch}
.plates{display:grid;grid-template-columns:repeat(3,1fr);gap:10px;margin-bottom:12px}
.plate{background:var(--paper);border:1px solid var(--rule);border-radius:6px;padding:10px 14px}
.plate b{display:block;font-weight:500;font-size:13px;color:var(--asphalt-2)}
.plate span{font:600 22px/1.2 var(--cond)}
.plate.good{border-color:var(--live);box-shadow:inset 4px 0 0 var(--live)}
.plate.good span{color:var(--live)}
.plate.bad{border-color:var(--alarm);box-shadow:inset 4px 0 0 var(--alarm)}
.plate.bad span{color:var(--alarm)}
.plate.busy{border-color:var(--asphalt-2);box-shadow:inset 4px 0 0 var(--asphalt-2)}
#log{margin:0 0 26px;padding:14px 16px;background:var(--asphalt);color:#fff;border-radius:6px;font-size:16px;min-height:52px}
#log.err{background:var(--alarm)}
section{background:var(--paper);border:1px solid var(--rule);border-radius:6px;padding:16px 18px 18px;margin-bottom:14px}
h2{margin:0 0 2px;font:600 22px/1.2 var(--cond)}
.why{margin:0 0 12px;color:var(--asphalt-2);font-size:14px;max-width:62ch}
ol{list-style:none;margin:0;padding:0;display:flex;flex-wrap:wrap;gap:10px;counter-reset:step}
ol li{counter-increment:step;display:flex;align-items:center;gap:8px}
ol li::before{content:counter(step);font:700 16px/1 var(--cond);color:var(--asphalt-2);width:14px}
button{font:600 17px/1 var(--cond);letter-spacing:.01em;padding:11px 16px;border-radius:5px;cursor:pointer;
 border:1.5px solid var(--asphalt);background:#fff;color:var(--asphalt)}
button:hover{background:var(--survey)}
button[data-push]{border-color:var(--asphalt);box-shadow:inset 5px 0 0 var(--lane);padding-left:20px}
button:disabled{opacity:.4;cursor:not-allowed}
.push-note{display:flex;align-items:center;gap:8px;margin-top:12px;font-size:13px;color:var(--asphalt-2)}
.push-note i{width:14px;height:14px;background:var(--lane);border-radius:2px;flex:none}
.links{display:flex;flex-wrap:wrap;gap:6px 20px}
a{color:var(--asphalt);font-weight:600;text-underline-offset:3px}
details{margin-top:18px;font-size:13px;color:var(--asphalt-2)}
summary{cursor:pointer;font-weight:600}
pre{white-space:pre-wrap;background:var(--paper);border:1px solid var(--rule);border-radius:6px;padding:10px;max-height:320px;overflow:auto;font-size:12px}
:focus-visible{outline:3px solid var(--asphalt);outline-offset:2px}
@media (max-width:640px){.plates{grid-template-columns:1fr}main{padding:20px 14px 32px}}
</style></head><body><main>
<h1>FleetPulse drill console</h1>
<p class="sub">Runs on this laptop only. Do one step at a time. Each button stays locked until its step finishes.</p>
<div class="plates" aria-live="polite">
 <div class="plate" id="pCluster"><b>Cluster</b><span id="cluster">Checking</span></div>
 <div class="plate" id="pPhase"><b>Processor rollout</b><span id="phase">-</span></div>
 <div class="plate" id="pCurrent"><b>Running now</b><span id="current">Nothing</span></div>
</div>
<p id="log" role="status">Connecting to the drill window.</p>
<section>
 <h2>Case 1: trucks go silent</h2>
 <p class="why">Five trucks stop sending positions. VehicleSilent fires in about a minute. Their pins turn to grey rings on the map.</p>
 <ol><li><button data-a="silence">Silence 5 trucks</button></li><li><button data-a="restore">Restore trucks</button></li></ol>
</section>
<section>
 <h2>Case 2: release goes bad</h2>
 <p class="why">Ship a good release first, then a slow one. The canary analysis fails and the rollout stops by itself. Reset reverts the bad commit.</p>
 <ol><li><button data-a="good" data-push="1">Ship good release</button></li><li><button data-a="bad" data-push="1">Ship bad release</button></li><li><button data-a="reset" data-push="1">Reset to last good</button></li></ol>
 <p class="push-note"><i aria-hidden="true"></i>Buttons with a yellow edge push a commit to main. You confirm each one.</p>
</section>
<section>
 <h2>Before the demo</h2>
 <p class="why">Sends one test alert to Telegram and email. No truck changes.</p>
 <button data-a="testalert">Send test alert</button>
</section>
<section>
 <h2>Dashboards</h2>
 <p class="why">These links work while ui.ps1 is running.</p>
 <div class="links">
  <a href="http://localhost:8080" target="_blank" rel="noopener">Fleet map</a>
  <a href="http://localhost:3000/d/fleet-health" target="_blank" rel="noopener">Grafana</a>
  <a href="http://localhost:3100/rollouts/fleet" target="_blank" rel="noopener">Rollouts</a>
  <a href="http://localhost:8081" target="_blank" rel="noopener">Argo CD</a>
 </div>
</section>
<details><summary>Raw output of the last step</summary><pre id="raw"></pre></details>
</main>
<script>
const token = new URLSearchParams(location.search).get('t') || '';
const buttons = Array.from(document.querySelectorAll('button[data-a]'));
const $ = id => document.getElementById(id);
const labels = {testalert: 'Send test alert'};
buttons.forEach(b => labels[b.dataset.a] = b.textContent);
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
    $('cluster').textContent = s.clusterReachable ? 'Reachable' : 'Not reachable. Run up.ps1, then ui.ps1';
    $('pCluster').className = 'plate ' + (s.clusterReachable ? 'good' : 'bad');
    $('phase').textContent = s.rolloutPhase;
    $('pPhase').className = 'plate ' + ({Healthy: 'good', Degraded: 'bad'}[s.rolloutPhase] || (s.rolloutPhase === 'unknown' ? '' : 'busy'));
    $('current').textContent = s.busy ? (labels[s.currentAction] || s.currentAction) : 'Nothing';
    $('pCurrent').className = 'plate' + (s.busy ? ' busy' : '');
    $('log').textContent = s.summary;
    $('log').classList.toggle('err', /^Failed/.test(s.summary));
    setButtons(s.busy);
    const l = await api('/api/log');
    $('raw').textContent = l.log || 'No step has run yet.';
  } catch (e) {
    $('log').textContent = 'Lost the connection to the drill window: ' + e.message + '. Check that drill.ps1 is still running.';
    $('log').classList.add('err');
  }
}
buttons.forEach(b => b.addEventListener('click', async () => {
  const pushes = !!b.dataset.push;
  if (pushes && !confirm(b.textContent + ' pushes a commit to main. Push it now?')) return;
  setButtons(true);
  try {
    await api('/api/action', 'POST', {action: b.dataset.a, confirmed: pushes});
  } catch (e) {
    $('log').textContent = 'Not started: ' + e.message;
    $('log').classList.add('err');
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
