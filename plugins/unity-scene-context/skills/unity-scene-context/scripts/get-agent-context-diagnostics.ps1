#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path,
    [switch]$AllowLegacyProjectRoot,
    [switch]$Probe,
    [switch]$IncludeCli,
    [switch]$WaitUntilReady,
    [switch]$ReadConsoleErrors,
    [string]$CommandSearch,
    [string]$UnityCliPath,
    [ValidateRange(1,60)][int]$CliRecoveryTimeoutSeconds=30,
    [ValidateRange(1, 60)][int]$TimeoutSeconds = 5
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'agent-context-client.psm1') -Force -DisableNameChecking
$root = Resolve-AgentContextProjectRoot -UnityProjectRoot $UnityProjectRoot -StartPath $StartPath -AllowLegacyProjectRoot:$AllowLegacyProjectRoot
$context = Join-Path $root 'Library/AgentContext'
$before = Get-AgentContextBridgeDiagnostics -ContextRoot $context
$probeResult = [ordered]@{ attempted = [bool]$Probe; responded = $false; error = $null }
if ($Probe) {
    try {
        $result = & (Join-Path $PSScriptRoot 'invoke-agent-context.ps1') -Operation editorStatus -UnityProjectRoot $root -AllowLegacyProjectRoot:$AllowLegacyProjectRoot -TimeoutSeconds $TimeoutSeconds -DisableCliRecovery
        $probeResult.responded = [bool]$result.success
    } catch { $probeResult.error = $_.Exception.Message }
}
$cli=$null
if($IncludeCli -or $WaitUntilReady -or $ReadConsoleErrors -or $CommandSearch -or ($Probe -and -not $probeResult.responded -and $probeResult.error -match '(response_timeout|editor_unavailable|editor_not_idle):')){
    $cli=Invoke-SceneCliDiagnostics -Root $root -UnityCliPath $UnityCliPath -TimeoutSeconds $CliRecoveryTimeoutSeconds -WaitUntilReady:$WaitUntilReady -ReadConsoleErrors:$ReadConsoleErrors -CommandSearch $CommandSearch -ExpectedEditorProcessId ([int]$before.recordedEditorProcessId)
}
$after = Get-AgentContextBridgeDiagnostics -ContextRoot $context
[ordered]@{ cli=$cli; before = $before; after = $after; heartbeatAdvanced = ($null -ne $before.heartbeatAtUtc -and $null -ne $after.heartbeatAtUtc -and [DateTime]::Parse($after.heartbeatAtUtc) -gt [DateTime]::Parse($before.heartbeatAtUtc)); statusProbe = $probeResult } | ConvertTo-Json -Depth 20
