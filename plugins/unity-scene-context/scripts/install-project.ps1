[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$installer = Join-Path $PSScriptRoot '..\skills\unity-scene-context\scripts\install-project.ps1'
if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
    throw "The canonical Unity Scene Context project installer is missing: $installer"
}

& $installer @PSBoundParameters
