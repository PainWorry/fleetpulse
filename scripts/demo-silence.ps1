# Silence N trucks (or restore all) through the simulator's admin API, from inside the pod.
# The Python passed to -c must contain NO double quotes: PS 5.1 mangles them in native arguments.
param([int]$Count = 0, [switch]$Restore)
. "$PSScriptRoot\_common.ps1"

if ($Restore) {
    $py = "import urllib.request as u; r = u.urlopen(u.Request('http://127.0.0.1:8080/admin/restore', data=b'', method='POST'), timeout=5); print(r.read().decode())"
} else {
    if ($Count -lt 1) { throw 'use -Count N (N >= 1) or -Restore' }
    $py = "import json, urllib.request as u; r = u.urlopen(u.Request('http://127.0.0.1:8080/admin/silence', data=json.dumps({'count': $Count}).encode(), headers={'Content-Type': 'application/json'}, method='POST'), timeout=5); print(r.read().decode())"
}
if ($py.Contains('"')) { throw 'internal: python snippet must not contain double quotes' }
Invoke-Native { kubectl -n fleet exec deploy/simulator -- python -c $py }
