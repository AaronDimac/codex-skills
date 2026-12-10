#requires -Version 7.6
#requires -PSEdition Core
<##
.SYNOPSIS
Prints the resolved skill and Unity project paths used by Scene Context.

.PARAMETER UnityProjectRoot
An explicit Unity project root containing Assets, Packages, and ProjectSettings.

.PARAMETER StartPath
The path from which to discover a nested Unity project when no explicit root is supplied.

.PARAMETER AllowLegacyProjectRoot
Explicitly allows a legacy root without a Packages directory.
#>
[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path,
    [switch]$AllowLegacyProjectRoot
)

Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
$resolver = Join-Path $PSScriptRoot 'resolve-unity-project-root.ps1'
if (-not (Test-Path -LiteralPath $resolver -PathType Leaf)) { throw "Unity root resolver is missing: $resolver" }

$resolverArguments = @('-StartPath', $StartPath)
if (-not [string]::IsNullOrWhiteSpace($UnityProjectRoot)) { $resolverArguments = @('-UnityProjectRoot', $UnityProjectRoot) + $resolverArguments }
if ($AllowLegacyProjectRoot) { $resolverArguments += '-AllowLegacyProjectRoot' }
$rootOutput = & (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $resolver @resolverArguments
if ($LASTEXITCODE -ne 0) { throw 'Unity project root resolution failed.' }
$root = [string]($rootOutput | Select-Object -Last 1)
if ([string]::IsNullOrWhiteSpace($root)) { throw 'Unity project root resolution returned no path.' }

$resolvedRoot = [System.IO.Path]::GetFullPath($root)
$skillDirectory = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$paths = [ordered]@{
    skillDirectory = $skillDirectory
    unityProjectRoot = $resolvedRoot
    exporterSourceDirectory = Join-Path $resolvedRoot 'Assets/Editor/AgentContext'
    agentContextDirectory = Join-Path $resolvedRoot 'Library/AgentContext'
    requestsDirectory = Join-Path $resolvedRoot 'Library/AgentContext/Requests'
    responsesDirectory = Join-Path $resolvedRoot 'Library/AgentContext/Responses'
    resultsDirectory = Join-Path $resolvedRoot 'Library/AgentContext/Results'
}
$paths | ConvertTo-Json -Depth 4
