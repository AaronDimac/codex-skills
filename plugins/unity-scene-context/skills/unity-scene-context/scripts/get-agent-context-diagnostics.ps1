[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path,
    [switch]$AllowLegacyProjectRoot,
    [switch]$Probe,
    [ValidateRange(1, 60)][int]$TimeoutSeconds = 5
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-context-client.psm1') -Force -DisableNameChecking
$root = Resolve-AgentContextProjectRoot -UnityProjectRoot $UnityProjectRoot -StartPath $StartPath -AllowLegacyProjectRoot:$AllowLegacyProjectRoot
$context = Join-Path $root 'Library\AgentContext'
$before = Get-AgentContextBridgeDiagnostics -ContextRoot $context
$probeResult = [ordered]@{ attempted = [bool]$Probe; responded = $false; error = $null }
if ($Probe) {
    try {
        $result = & (Join-Path $PSScriptRoot 'invoke-agent-context.ps1') -Operation editorStatus -UnityProjectRoot $root -AllowLegacyProjectRoot:$AllowLegacyProjectRoot -TimeoutSeconds $TimeoutSeconds
        $probeResult.responded = [bool]$result.success
    } catch { $probeResult.error = $_.Exception.Message }
}
$after = Get-AgentContextBridgeDiagnostics -ContextRoot $context
[ordered]@{ before = $before; after = $after; heartbeatAdvanced = ($null -ne $before.heartbeatAtUtc -and $null -ne $after.heartbeatAtUtc -and [DateTime]::Parse($after.heartbeatAtUtc) -gt [DateTime]::Parse($before.heartbeatAtUtc)); statusProbe = $probeResult } | ConvertTo-Json -Depth 8
