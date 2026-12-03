# Prints NOTHING and exits 0 when no hourly-billed fleetpulse resource exists; otherwise lists them and exits 1.
# Uses describe-* calls, not the tagging API (which still lists recently terminated resources).
. "$PSScriptRoot\_common.ps1"
$tag = 'Name=tag:Project,Values=fleetpulse'

$checks = [ordered]@{
    instance = { aws ec2 describe-instances --filters $tag 'Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down' --query 'Reservations[].Instances[].[InstanceId,State.Name,InstanceType]' --output text }
    volume   = { aws ec2 describe-volumes --filters $tag --query 'Volumes[].[VolumeId,State,Size]' --output text }
    eip      = { aws ec2 describe-addresses --filters $tag --query 'Addresses[].[AllocationId,PublicIp]' --output text }
    nat      = { aws ec2 describe-nat-gateways --filter $tag 'Name=state,Values=pending,available,deleting' --query 'NatGateways[].[NatGatewayId,State]' --output text }
}
$found = @()
foreach ($kind in $checks.Keys) {
    $found += @(Invoke-Native $checks[$kind]) | Where-Object { $_ -and $_.Trim() } | ForEach-Object { "$kind  $_" }
}
if ($found.Count -gt 0) {
    $found | ForEach-Object { Write-Host "STILL BILLING: $_" -ForegroundColor Red }
    exit 1
}
