#requires -Version 7.0
param([Parameter(Mandatory)][string]$ChecksJson, [Parameter(Mandatory)][string]$Commit)
$ErrorActionPreference = 'Stop'
$checks = (ConvertFrom-Json -InputObject $ChecksJson).check_runs
$check = $checks | Where-Object { $_.name -eq 'security-regression' -and $_.app.id -eq 15368 -and $_.head_sha -ceq $Commit } | Sort-Object id -Descending | Select-Object -First 1
if (-not $check -or $check.status -ne 'completed' -or $check.conclusion -ne 'success') {
    throw 'The release commit must pass the security-regression check before building a release.'
}
