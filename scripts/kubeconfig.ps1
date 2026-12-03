# Fetch the node's kubeconfig (server = https://127.0.0.1:16443) from SSM into $HOME\.kube\fleetpulse.yaml.
. "$PSScriptRoot\_common.ps1"

$value = (Invoke-Native { aws ssm get-parameter --name $KubeconfigParam --with-decryption --query Parameter.Value --output text }) -join "`n"
if ($value -notmatch 'certificate-authority-data') { throw "$KubeconfigParam still holds the placeholder; the node has not finished bootstrapping" }
New-Item -ItemType Directory -Force (Split-Path $env:KUBECONFIG) | Out-Null
Write-Utf8NoBom $env:KUBECONFIG ($value.TrimEnd() + "`n")
Write-Log "kubeconfig written to $env:KUBECONFIG"
