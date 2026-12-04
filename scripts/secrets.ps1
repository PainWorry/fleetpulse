# §4.7: Telegram bot Secret + AlertmanagerConfig from env vars. Never committed. Idempotent (kubectl apply).
. "$PSScriptRoot\_common.ps1"

$token = $env:TELEGRAM_BOT_TOKEN
$chat = $env:TELEGRAM_CHAT_ID
if (-not $token -or -not $chat) { throw 'set $env:TELEGRAM_BOT_TOKEN and $env:TELEGRAM_CHAT_ID first' }
# Strict formats also keep the values from breaking out of the YAML below.
if ($token -notmatch '^\d+:[A-Za-z0-9_-]+$') { throw 'TELEGRAM_BOT_TOKEN does not look like <digits>:<token>' }
if ($chat -notmatch '^-?\d+$') { throw 'TELEGRAM_CHAT_ID must be an integer (group ids are negative)' }

$yaml = @"
apiVersion: v1
kind: Secret
metadata: {name: telegram-bot, namespace: monitoring}
type: Opaque
stringData: {token: '$token'}
---
apiVersion: monitoring.coreos.com/v1alpha1
kind: AlertmanagerConfig
metadata: {name: fleet-telegram, namespace: monitoring, labels: {fleetpulse/amcfg: "true"}}
spec:
  route:
    receiver: telegram
    matchers: [{name: team, value: fleetpulse, matchType: "="}]
    groupBy: [alertname, namespace]
    groupWait: 15s
    groupInterval: 30s
    repeatInterval: 1h
  receivers:
  - name: telegram
    telegramConfigs:
    - botToken: {name: telegram-bot, key: token}
      chatID: $chat
      sendResolved: true
"@ -replace "`r`n", "`n"

# Piped through stdin so the token never appears in a process command line.
# Retried: right after Argo CD installs kps, the AlertmanagerConfig kind can take seconds to be served
# ("no matches for kind"); kubectl apply is idempotent. kubectl's own error stays visible on stderr.
$attempts = 6
for ($i = 1; $i -le $attempts; $i++) {
    if (Test-Native { $yaml | kubectl apply -f - }) { break }
    if ($i -eq $attempts) { throw "kubectl apply of Telegram routing failed $attempts times; see the kubectl error above" }
    Write-Log "apply failed (attempt $i/$attempts); retrying in 10 s"
    Start-Sleep -Seconds 10
}
Write-Log 'Telegram routing applied (namespace monitoring)'
