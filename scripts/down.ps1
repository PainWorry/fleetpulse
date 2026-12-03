# Tear down everything that costs per hour, then prove it with cost-check.ps1.
. "$PSScriptRoot\_common.ps1"
Assert-K3sStack

Stop-RecordedProcess (Join-Path $StateDir 'ui.pid')
Stop-RecordedProcess (Join-Path $StateDir 'tunnel.pid')
Invoke-Native { terraform "-chdir=$K3sDir" destroy -auto-approve "-var-file=$K3sVarFile" }
& "$PSScriptRoot\cost-check.ps1"
Write-Log 'down: nothing billable left in the k3s stack (ECR images + state bucket remain, cents/month)'
