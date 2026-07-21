<##
.SYNOPSIS
Installs or updates the Unity Scene Context exporter in a Unity project.

.PARAMETER UnityProjectRoot
The Unity project root: the folder that directly contains both Assets and
ProjectSettings. In Unity Hub, right-click the project and choose "Show in
Explorer"; copy the path of the folder Explorer highlights. Do not copy the
breadcrumb path, which commonly points to the folder containing the project.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UnityProjectRoot,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$installer = Join-Path $PSScriptRoot '..\skills\unity-scene-context\scripts\install-project.ps1'
if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
    throw "The canonical Unity Scene Context project installer is missing: $installer"
}

powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer @PSBoundParameters
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
