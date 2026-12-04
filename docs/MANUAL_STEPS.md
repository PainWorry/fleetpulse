# FleetPulse: manual steps (replication guide)

Every step you do by hand, in order, so you can rebuild or reproduce the demo later.

Legend:
- **[YOU]** done by hand, outside the scripts (console, browser, Telegram, GitHub).
- **[SCRIPT]** a repo script does it. Run it from PowerShell 5.1 in the repo root.
- **[CHECK]** verify before moving on.

Never paste tokens, keys or chat IDs into chat or Git. Keep them in environment variables for one PowerShell window only.

---

## 0. Personal AWS sandbox (once per account)

1. **[YOU]** Use a personal AWS account. Never an employer account.
2. **[YOU]** Create a local AWS CLI profile named `fleetpulse` with region `ap-southeast-1`:
   `aws configure --profile fleetpulse`
   The scripts set `AWS_PROFILE=fleetpulse` themselves.
3. **[YOU]** Check the identity: `aws sts get-caller-identity --profile fleetpulse`.
4. **[SCRIPT or YOU]** Bootstrap the Terraform state bucket from `infra/bootstrap` (`terraform init` then `apply`). Record the bucket name; you need it for step 3 below.
5. **[SCRIPT or YOU]** Apply `infra/global`: ECR repos, the budget alarm `fleetpulse-monthly`, and the GitHub OIDC role `fleetpulse-ci`.
   - Set `ci_oidc_subject` to GitHub's immutable subject for your repo, in the form `repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/main`. Take the IDs from the GitHub repo API, not from the repo name. A wrong subject gives `Not authorized to perform sts:AssumeRoleWithWebIdentity`.
6. **[CHECK]** `aws budgets describe-budget` shows `fleetpulse-monthly`. ECR shows `fleetpulse/*`.

## 1. GitHub repository (once)

1. **[YOU]** Create the repo and push `main`.
2. **[YOU]** Add repo **variables** (Settings → Secrets and variables → Actions → Variables):
   - `AWS_CI_ROLE_ARN` = output of `infra/global`
   - `ECR_REGISTRY` = output of `infra/global`
3. **[CHECK]** Push to `main` runs the `ci` workflow. Pushes that touch `apps/**` also run `release`.

## 2. Telegram bot (once, then per session)

1. **[YOU]** In Telegram, message `@BotFather`, send `/newbot`, and copy the token (`digits:letters`).
2. **[YOU]** Open your bot in Telegram and press Start (a bot can only message a chat that started it).
3. **[YOU]** Get your chat ID from `@userinfobot` (groups use a negative ID).
4. **[YOU]** Every PowerShell window that runs `up.ps1` needs both variables:
   ```powershell
   $env:TELEGRAM_BOT_TOKEN = '<token>'
   $env:TELEGRAM_CHAT_ID = '<chat id>'
   ```
5. **[CHECK]** `[bool]$env:TELEGRAM_BOT_TOKEN; [bool]$env:TELEGRAM_CHAT_ID` both print `True`.

## 3. Cluster (k3s on EC2)

1. **[YOU]** Copy `infra/envs/k3s/k3s.example.tfvars` to `k3s.tfvars` (gitignored). Set your email and IP range there. Never commit it.
2. **[YOU]** Initialise Terraform once, with your state bucket:
   ```powershell
   terraform -chdir=infra/envs/k3s init -backend-config="bucket=<state_bucket>"
   ```
3. **[SCRIPT]** Bring the stack up. It applies Terraform only if no node exists, otherwise starts the stopped node. It re-arms the dead-man switch, opens the tunnel, installs Argo CD, and applies the Telegram routing:
   ```powershell
   scripts/up.ps1
   ```
   Note the printed dead-man deadline.
4. **[SCRIPT]** Open the UIs (Argo CD 8081, Grafana 3000, Rollouts 3100, fleet map 8080):
   ```powershell
   scripts/ui.ps1
   ```
5. **[CHECK]** All Argo CD apps are Synced and Healthy (`root`, `data`, `fleet`, `kube-prometheus-stack`, `argo-rollouts`). The topic `gps.raw` has 12 partitions. Redpanda and processors are Ready.

## 4. Demo (3 rehearsals, then the real one)

Read `docs/DEMO.md` first. Run in **Windows Terminal**, not conhost.

1. **[SCRIPT]** Baseline: `scripts/demo-reset.ps1 -Baseline`
2. **[SCRIPT]** Start both: `scripts/demo-silence.ps1 -Count 5` and `scripts/demo-release.ps1 -Good`
3. **[SCRIPT]** Watch the rollout: `kubectl argo rollouts get rollout processor -n fleet -w`
4. **[SCRIPT]** Restore the silenced trucks: `scripts/demo-silence.ps1 -Restore`
5. **[SCRIPT]** Bad release: `scripts/demo-release.ps1 -Bad`. Watch for the auto-abort.
6. **[SCRIPT]** Reset: `scripts/demo-reset.ps1`
7. **[YOU]** Check your phone: VehicleSilent, RolloutAborted, and the resolved message. Record what arrived.
8. **[SCRIPT]** Always end with `scripts/down.ps1`, even if the demo failed.
9. **[CHECK]** Cost Explorer and the `fleetpulse-monthly` budget. Confirm no `fleetpulse` instance is running.

## 5. CI gate proof (P3)

1. **[YOU]** Push the branch `demo/vulnerable-dep`. This does not run CI by itself.
2. **[YOU]** Open a **draft** pull request from `demo/vulnerable-dep` into `main`:
   `https://github.com/<owner>/<repo>/pull/new/demo/vulnerable-dep`
3. **[CHECK]** The Trivy job fails on the PyYAML CVE. Save the run URL and the PR number.
4. **[YOU]** Do not merge. Close the PR and delete the branch when the proof is recorded.

## 6. Teardown

1. **[SCRIPT]** `scripts/down.ps1` after every session.
2. **[CHECK]** No running `fleetpulse` instance. Month-to-date cost stays well under the cap.

## 7. Hygiene after the demo

1. **[YOU]** Rotate the AWS access key used for the profile. Delete the old key.
2. **[YOU]** Rotate the Telegram bot token in BotFather (`/revoke`), then update the variable.
3. **[YOU]** Check that no token or key appears in Git history or in chat logs.
