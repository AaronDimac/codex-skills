#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path,
    [ValidateRange(0,12)][int]$SearchDepth = 6,
    [switch]$AllowLegacyProjectRoot,
    [switch]$RepositoryOnly
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
if ($RepositoryOnly) {
    Import-Module (Join-Path $PSScriptRoot 'unity-project-discovery.psm1') -Force -DisableNameChecking
    Find-SceneRepositoryProjects -RepositoryRoot $StartPath -SearchDepth $SearchDepth
    exit 0
}
function FullPath([string]$p){(ConvertTo-AgentFullPath $p)}
function IsProject([string]$p){$required=@('Assets','ProjectSettings');if(-not $AllowLegacyProjectRoot){$required+='Packages'};foreach($name in $required){if(-not(Test-Path -LiteralPath (Join-Path $p $name) -PathType Container)){return $false}};return $true}
function RootRequirements(){if($AllowLegacyProjectRoot){'Assets, ProjectSettings (legacy override; Packages is absent)'}else{'Assets, Packages, and ProjectSettings'}}
if($UnityProjectRoot){$root=FullPath ((Resolve-Path -LiteralPath $UnityProjectRoot).Path);if(-not(IsProject $root)){throw "UnityProjectRoot is not a Unity project; expected $(RootRequirements): $root"};Write-Output $root;exit 0}
$base=FullPath ((Resolve-Path -LiteralPath $StartPath).Path);if(Test-Path -LiteralPath $base -PathType Leaf){$base=Split-Path $base -Parent}
$found=New-Object 'System.Collections.Generic.HashSet[string]' ((Get-AgentPathComparer));$cursor=$base
while($true){if(IsProject $cursor){[void]$found.Add($cursor)};$parent=Split-Path $cursor -Parent;if(-not $parent -or $parent -eq $cursor){break};$cursor=$parent}
$skip=@('Library','Temp','Logs','Obj','Build','Builds','Packages','.git','.vs','node_modules');$queue=New-Object System.Collections.Queue;$queue.Enqueue([pscustomobject]@{Path=$base;Level=0})
while($queue.Count){$item=$queue.Dequeue();if($item.Level -gt $SearchDepth){continue};foreach($dir in @(Get-ChildItem -LiteralPath $item.Path -Directory -Force -ErrorAction SilentlyContinue)){if($skip -contains $dir.Name -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)){continue};if($dir.Name -eq 'Assets'){$candidate=FullPath (Split-Path $dir.FullName -Parent);if(IsProject $candidate){[void]$found.Add($candidate)}};$queue.Enqueue([pscustomobject]@{Path=$dir.FullName;Level=$item.Level+1})}}
$result=@($found|Sort-Object);if($result.Count -eq 0){throw "Could not find a Unity project containing $(RootRequirements) below or above $base within SearchDepth $SearchDepth."};if($result.Count -gt 1){throw "Multiple Unity projects found; pass -UnityProjectRoot explicitly. Candidates: $($result -join ', ')"};Write-Output $result[0]
