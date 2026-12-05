# BUILD_PLAN 4.7: Alert routing from env vars: Telegram + email (Gmail SMTP). Never committed. Idempotent (kubectl apply).
# Creates Secret telegram-bot, Secret alert-email and AlertmanagerConfig fleet-telegram (both channels).
# The message template is gitops/platform/alert-message.tmpl (no secrets); it is embedded here as a YAML block.
. "$PSScriptRoot\_common.ps1"
Import-DotEnv

$token = $env:TELEGRAM_BOT_TOKEN
$chat = $env:TELEGRAM_CHAT_ID
$alertTo = $env:ALERT_EMAIL_TO
$smtpUser = $env:ALERT_SMTP_USER
$smtpPass = $env:ALERT_SMTP_PASSWORD
if (-not $token -or -not $chat -or -not $alertTo -or -not $smtpUser -or -not $smtpPass) {
    throw 'set TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID, ALERT_EMAIL_TO, ALERT_SMTP_USER and ALERT_SMTP_PASSWORD first'
}
# Strict formats also keep the values from breaking out of the YAML below.
if ($token -notmatch '^\d+:[A-Za-z0-9_-]+$') { throw 'TELEGRAM_BOT_TOKEN does not look like <digits>:<token>' }
if ($chat -notmatch '^-?\d+$') { throw 'TELEGRAM_CHAT_ID must be an integer (group ids are negative)' }
$emailPattern = '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'
if ($alertTo -notmatch $emailPattern) { throw 'ALERT_EMAIL_TO does not look like an email address' }
if ($smtpUser -notmatch $emailPattern) { throw 'ALERT_SMTP_USER does not look like a Gmail address' }
# Google shows app passwords in groups with spaces; the spaces are not part of the password.
$smtpPass = $smtpPass -replace '\s', ''
if ($smtpPass -notmatch '^[A-Za-z0-9]+$') { throw 'ALERT_SMTP_PASSWORD must be the Gmail app password (letters and digits only)' }

$templatePath = Join-Path $PSScriptRoot '..\gitops\platform\alert-message.tmpl'
if (-not (Test-Path $templatePath)) { throw "message template not found: $templatePath" }
$template = (Get-Content -Raw -Encoding UTF8 $templatePath) -replace "`r`n", "`n"

function Indent-Block([string]$Text, [int]$Spaces) {
    $pad = ' ' * $Spaces
    return ((($Text.TrimEnd("`n")) -split "`n") | ForEach-Object { $pad + $_ }) -join "`n"
}
$msgBlock = Indent-Block $template 8

$yaml = @"
apiVersion: v1
kind: Secret
metadata: {name: telegram-bot, namespace: monitoring}
type: Opaque
stringData: {token: '$token'}
---
apiVersion: v1
kind: Secret
metadata: {name: alert-email, namespace: monitoring}
type: Opaque
stringData: {password: '$smtpPass'}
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
    # Two children, both match every alert in this route. continue: true on the first one
    # lets the alert fall through to the email child; without it only Telegram would send.
    routes:
    - receiver: telegram
      continue: true
    - receiver: email
  receivers:
  - name: telegram
    telegramConfigs:
    - botToken: {name: telegram-bot, key: token}
      chatID: $chat
      parseMode: HTML
      sendResolved: true
      message: |
$msgBlock
  - name: email
    emailConfigs:
    - to: '$alertTo'
      from: '$smtpUser'
      smarthost: smtp.gmail.com:587
      authUsername: '$smtpUser'
      authPassword: {name: alert-email, key: password}
      requireTLS: true
      sendResolved: true
      headers:
      - key: Subject
        value: '[FleetPulse][{{ .Status | toUpper }}] {{ .GroupLabels.alertname }}'
      html: |
$msgBlock
"@ -replace "`r`n", "`n"

# Piped through stdin so the token and password never appear in a process command line.
# Retried: right after Argo CD installs kps, the AlertmanagerConfig kind can take seconds to be served
# ("no matches for kind"); kubectl apply is idempotent. kubectl's own error stays visible on stderr.
$attempts = 6
for ($i = 1; $i -le $attempts; $i++) {
    if (Test-Native { $yaml | kubectl apply -f - }) { break }
    if ($i -eq $attempts) { throw "kubectl apply of alert routing failed $attempts times; see the kubectl error above" }
    Write-Log "apply failed (attempt $i/$attempts); retrying in 10 s"
    Start-Sleep -Seconds 10
}
Write-Log 'Alert routing applied: Telegram + email (namespace monitoring)'

# Grafana admin (gitops/platform/kps-values.yaml -> grafana.admin.existingSecret). Created once per
# cluster with a random password, never overwritten, never printed: ui.ps1 copies it to the clipboard.
# Grafana waits (CreateContainerConfigError) until this exists, then starts by itself.
if (-not (Test-Native { kubectl -n monitoring get secret grafana-admin })) {
    $gpw = -join ((48..57) + (65..90) + (97..122) | Get-Random -Count 24 | ForEach-Object { [char]$_ })
    $gyaml = "apiVersion: v1`nkind: Secret`nmetadata: {name: grafana-admin, namespace: monitoring}`ntype: Opaque`nstringData: {admin-user: admin, admin-password: '$gpw'}`n"
    Invoke-Native { $gyaml | kubectl apply -f - }
    Write-Log 'Grafana admin secret created (grafana-admin)'
}
