#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$verify=Join-Path $PSScriptRoot '../.github/scripts/assert-release-checks.ps1'
$sha='0123456789abcdef0123456789abcdef01234567'
function Check-Case([object[]]$Runs,[bool]$Expected) {
    $rejected=$false
    try { & $verify -ChecksJson (@{check_runs=$Runs}|ConvertTo-Json -Depth 10 -Compress) -Commit $sha }
    catch { $rejected=$true }
    if($rejected -eq $Expected){throw 'Release check gate accepted or rejected an unexpected result.'}
}
function New-Check([int]$Id,[string]$Conclusion='success',[int]$App=15368,[string]$Head=$sha,[string]$Status='completed') {
    @{id=$Id;name='security-regression';app=@{id=$App};head_sha=$Head;status=$Status;conclusion=$Conclusion}
}
Check-Case @((New-Check 1)) $true
Check-Case @() $false
Check-Case @((New-Check 1 -Conclusion 'failure')) $false
Check-Case @((New-Check 1 -App 99)) $false
Check-Case @((New-Check 1 -Head 'other')) $false
Check-Case @((New-Check 1 -Status 'in_progress')) $false
Check-Case @((New-Check 1),(New-Check 2 -Conclusion 'failure')) $false
Check-Case @((New-Check 1 -Conclusion 'failure'),(New-Check 2)) $true
Write-Host 'Release check gate tests passed.'
