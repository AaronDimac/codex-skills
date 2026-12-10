#requires -Version 7.6
#requires -PSEdition Core
<##
.SYNOPSIS
Installs or updates the Unity Scene Context exporter in a Unity project.

.PARAMETER UnityProjectRoot
The Unity project root: the folder that directly contains Assets, Packages,
and ProjectSettings. In Unity Hub, right-click the project and choose "Show in
Explorer"; copy the path of the folder Explorer highlights. Do not copy the
breadcrumb path, which commonly points to the folder containing the project.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$UnityProjectRoot,

    [switch]$Force,
    [switch]$InstallUnityCli,
    [switch]$InstallUnityPipeline,
    [switch]$ReplaceUnityPipeline,
    [string]$UnityPipelineVersion,
    [string]$UnityCliPath,
    [switch]$AllowLegacyProjectRoot,
    [ValidateRange(1,600)][int]$WaitForReadySeconds = 90
)

Import-Module (Join-Path $PSScriptRoot '../skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -and $InstallUnityCli) { throw 'Automatic Unity CLI installation is Windows-only. Install the CLI separately and pass -UnityCliPath if needed.' }
$installer = Join-Path $PSScriptRoot '../skills/unity-scene-context/scripts/install-project.ps1'
if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
    throw "The canonical Unity Scene Context project installer is missing: $installer"
}

$forward = @('-UnityProjectRoot', $UnityProjectRoot, '-WaitForReadySeconds', $WaitForReadySeconds)
if ($Force) { $forward += '-Force' }
if ($InstallUnityPipeline) { $forward += '-InstallUnityPipeline' }
if ($ReplaceUnityPipeline) { $forward += '-ReplaceUnityPipeline' }
if ($PSBoundParameters.ContainsKey('UnityPipelineVersion')) { $forward += @('-UnityPipelineVersion', $UnityPipelineVersion) }
if ($UnityCliPath) { $forward += @('-UnityCliPath', $UnityCliPath) }
if ($InstallUnityCli) { Write-Warning '-InstallUnityCli is handled by scripts\install-agent-skill.ps1; the project exporter installer never modifies the user-global CLI.' }
if ($AllowLegacyProjectRoot) { $forward += '-AllowLegacyProjectRoot' }
if ($WhatIfPreference) { $forward += '-WhatIf' }
& (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $installer @forward
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
