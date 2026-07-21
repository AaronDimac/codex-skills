<##
.SYNOPSIS
Resolves one Unity project root from an explicit path or a bounded search.
#>
[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'

function ConvertTo-NormalizedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Test-UnityProjectRoot {
    param([Parameter(Mandatory = $true)][string]$Path)
    (Test-Path -LiteralPath (Join-Path $Path 'Assets') -PathType Container) -and
        (Test-Path -LiteralPath (Join-Path $Path 'ProjectSettings') -PathType Container)
}

if (-not [string]::IsNullOrWhiteSpace($UnityProjectRoot)) {
    $resolvedPath = (Resolve-Path -LiteralPath $UnityProjectRoot).Path
    $resolved = ConvertTo-NormalizedPath $resolvedPath
    if (-not (Test-UnityProjectRoot $resolved)) {
        throw "UnityProjectRoot is not a Unity project; expected Assets and ProjectSettings: $resolved"
    }
    Write-Output $resolved
    exit 0
}

$startPathResolved = (Resolve-Path -LiteralPath $StartPath).Path
$start = ConvertTo-NormalizedPath $startPathResolved
if (Test-Path -LiteralPath $start -PathType Leaf) { $start = Split-Path -Parent $start }
$candidates = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$current = $start
while ($true) {
    if (Test-UnityProjectRoot $current) { [void]$candidates.Add($current) }
    $parent = Split-Path -Parent $current
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) { break }
    $current = $parent
}

# Search descendants to depth four from the starting directory. Only directories
# named Assets are considered, and every candidate is revalidated as a project.
foreach ($assets in @(Get-ChildItem -LiteralPath $start -Directory -Filter Assets -Recurse -Depth 4 -Force -ErrorAction SilentlyContinue)) {
    $candidate = ConvertTo-NormalizedPath (Split-Path -Parent $assets.FullName)
    if (Test-UnityProjectRoot $candidate) { [void]$candidates.Add($candidate) }
}

$unique = @($candidates | Sort-Object)
if ($unique.Count -eq 0) { throw "Could not find a Unity project below or above $start" }
if ($unique.Count -gt 1) { throw "Multiple Unity projects found; pass -UnityProjectRoot explicitly. Candidates: $($unique -join ', ')" }
Write-Output $unique[0]
