# FleetPulse: run manual (latest, 2026-12-05)

One session from a cold start to teardown. Images on `main`: `sha-7d7eeff`.
One-time setup (AWS profile, state bucket, GitHub variables, Telegram bot) is in [MANUAL_STEPS.md](MANUAL_STEPS.md).

Rules for the whole session:
- Start every terminal with `Set-Location <path-to-your-fleetpulse-clone>`.
- Commit local changes before the demo: the push buttons refuse a dirty tree.
- Use **Windows Terminal**, PowerShell 5.1, in the repo root.
- Secrets live in the repo-root `.env` (gitignored, readable only by your Windows user). `up.ps1` and `secrets.ps1` load it.
- Never paste tokens or passwords into chat or Git.
- Always finish with `down.ps1`, even if something failed.

## 0. Once: Gmail app password (new for email alerts)
1. Google account → Security → turn on 2-Step Verification (required for app passwords).
2. Google account → Security → App passwords → create one named `fleetpulse`.
3. Copy the 16-character password. You will put it in `.env` in step 1.

## 1. Once: fill in `.env`
`.env` already exists in the repo root (copied from `.env.example`, access limited to your user). Open it and fill in the 5 values:
```powershell
notepad .env
```
```
TELEGRAM_BOT_TOKEN=<digits:token from BotFather>
TELEGRAM_CHAT_ID=<chat id>
ALERT_EMAIL_TO=<address that receives alerts>
ALERT_SMTP_USER=<gmail address that sends>
ALERT_SMTP_PASSWORD=<16-char app password>
```
- One `KEY=value` per line, no spaces around `=`. Quotes are optional.
- A variable set in the terminal (`$env:...`) wins over `.env`.
- On a new machine: `Copy-Item .env.example .env`, then fill it in.
- Check that it is not tracked: `git check-ignore .env` prints `.env`.

## 2. Terminal A: start the environment (costs money)
```powershell
aws sts get-caller-identity --profile fleetpulse
powershell -ExecutionPolicy Bypass -File .\scripts\up.ps1
```
- First line: `loaded from .env: TELEGRAM_BOT_TOKEN, ...` (names only, never values).
- Takes about 6-10 min. It creates the node (or starts a stopped one), arms the 4 h dead-man switch, opens the SSM tunnel, installs Argo CD, applies Telegram + email routing, and waits for all apps.
- Done when the last line reads `environment up in mm:ss. Next: scripts/ui.ps1`.
- Write down the yellow line `Dead-man switch: node stops at HH:mm`.
- If it stops with `set these env vars first: ...`, those keys are empty in `.env` (step 1).

## 3. Check the stack
```powershell
kubectl --kubeconfig $HOME\.kube\fleetpulse.yaml -n argocd get applications
kubectl --kubeconfig $HOME\.kube\fleetpulse.yaml -n fleet get pods
kubectl --kubeconfig $HOME\.kube\fleetpulse.yaml -n monitoring get svc | Select-String alertmanager
```
Expected: 5 apps `Synced Healthy`; processor 4/4, receiver 2/2, simulator, fleet-map, Valkey, Redpanda Running; service `kps-alertmanager` on port 9093.
"Connection refused" means the tunnel dropped: run `.\scripts\tunnel.ps1`.

## 4. Terminal B: open the UIs
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\ui.ps1
```
| UI | URL |
|:---|:---|
| Argo CD | http://localhost:8081 |
| Grafana (dashboard `fleet-health`) | http://localhost:3000/d/fleet-health |
| Argo Rollouts | http://localhost:3100/rollouts/fleet |
| Fleet map | http://localhost:8080 |

**No login needed.** Argo CD opens read-only and Grafana opens as Viewer. Admin rights are not needed for the demo: changes go through Git.
If you need admin anyway, this copies the password to the clipboard (never printed):
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\ui.ps1 -AdminPassword grafana   # or argocd
```
After a demo push, the UIs stay up. If a page shows "failed to fetch", run `ui.ps1` again.

## 5. Terminal C: drill console
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\drill.ps1
```
It opens `http://localhost:8090/?t=<token>` in the browser. Use that exact link; without the token the page returns 403.

1. Press **Send test alert**. Within ~30 s one message arrives on Telegram and one by email. If the email is in spam, mark it "Not spam".
2. Case 1: press **Silence 5 trucks**. Within about 1 min: Grafana "Silent vehicles" shows 5, one grouped VehicleSilent message lists the trucks.
3. Press **Restore trucks**. A RESOLVED message follows.
4. Case 2 (pushes to `main`, confirm the dialog): **Ship good release** → canary 25% → analysis passes → 100% (`v1.1.0`).
5. **Ship bad release** → analysis fails on `e2e-p95` → automatic abort → RolloutAborted message.
6. **Reset to last good** → `git revert`, Rollout Healthy.

Terminal fallback, same steps: `demo-silence.ps1 -Count 5` / `-Restore`, `demo-release.ps1 -Good` / `-Bad`, `demo-reset.ps1`.
Live view: `kubectl argo rollouts get rollout processor -n fleet -w`.

## 6. Teardown (always)
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\down.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\ui.ps1 -Stop
powershell -ExecutionPolicy Bypass -File .\scripts\tunnel.ps1 -Stop
aws ec2 describe-instances --profile fleetpulse --region ap-southeast-1 --filters "Name=tag:Project,Values=fleetpulse" "Name=instance-state-name,Values=running" --query "Reservations[].Instances[].InstanceId" --output text
```
The last command must print nothing. Stop the drill console with Ctrl+C in terminal C.

## Troubleshooting
| Symptom | Fix |
|:---|:---|
| `set these env vars first` | Fill the listed keys in `.env` (step 1) |
| `.env line N: expected KEY=VALUE` | Fix that line: `KEY=value`, key in capitals |
| `TELEGRAM_BOT_TOKEN does not look like <digits>:<token>` | Copy the full token from BotFather, no quotes or spaces inside |
| kubectl "connection refused" on 127.0.0.1:16443 | `.\scripts\tunnel.ps1` |
| No email, Telegram works | Check the app password (no spaces), 2-Step Verification on, spam folder |
| Drill page shows "cluster not reachable" | Tunnel is down, or `up.ps1` has not finished |
| Push button returns "Confirm first" | Press the button again and accept the dialog |
| Drill console: `cannot pull with rebase: You have unstaged changes` | Commit (or `git stash`) local changes first; the push buttons need a clean tree |
| Everything "connection refused" after a pause | SSM tunnel closed after ~20 min idle: `.\scripts\tunnel.ps1`, then `.\scripts\ui.ps1` |
| Grafana or Argo CD "failed to fetch" | Port-forward died (pod restarted): `.\scripts\ui.ps1` |
| App stuck OutOfSync in Argo CD | Refresh the app in the UI; see CHANGELOG for the one-time operation reset |
