<##
.SYNOPSIS
Installs or updates the Unity Scene Context exporter in a Unity project.

.PARAMETER UnityProjectRoot
The Unity project root: the folder that directly contains both Assets and
ProjectSettings. In Unity Hub, right-click the project and choose "Show in
Explorer"; copy the path of the folder Explorer highlights. Do not copy the
breadcrumb path, which commonly points to the folder containing the project.

.EXAMPLE
.\install-project.ps1 -UnityProjectRoot 'C:\src\my-repo\UnityProject' -Force
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UnityProjectRoot,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Get-PortableRelativePath {
    param(
        [Parameter(Mandatory = $true)][string]$BasePath,
        [Parameter(Mandatory = $true)][string]$TargetPath
    )

    $separator = [System.IO.Path]::DirectorySeparatorChar
    $normalizedBase = [System.IO.Path]::GetFullPath($BasePath).TrimEnd($separator) + $separator
    $normalizedTarget = [System.IO.Path]::GetFullPath($TargetPath)
    $baseUri = [Uri]$normalizedBase
    $targetUri = [Uri]$normalizedTarget
    return [Uri]::UnescapeDataString($baseUri.MakeRelativeUri($targetUri).ToString()).Replace('/', $separator)
}

$project = (Resolve-Path -LiteralPath $UnityProjectRoot).Path
foreach ($requiredDirectory in @('Assets', 'ProjectSettings')) {
    if (-not (Test-Path -LiteralPath (Join-Path $project $requiredDirectory) -PathType Container)) {
        throw "UnityProjectRoot is not a Unity project; missing $requiredDirectory at $project"
    }
}

$source = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\assets\unity\Editor\AgentContext'))
if (-not (Test-Path -LiteralPath $source -PathType Container)) {
    throw "The bundled Unity exporter is missing: $source"
}

$sourceFiles = @(Get-ChildItem -LiteralPath $source -Filter '*.cs' -File)
if ($sourceFiles.Count -eq 0) {
    throw "The bundled Unity exporter contains no C# files: $source"
}

$editorDirectory = Join-Path $project 'Assets\Editor'
$destination = Join-Path $editorDirectory 'AgentContext'
if (Test-Path -LiteralPath $editorDirectory -PathType Leaf) {
    throw "The Unity Editor destination is a file, not a directory: $editorDirectory"
}
if (Test-Path -LiteralPath $destination -PathType Leaf) {
    throw "The exporter destination is a file, not a directory: $destination"
}

# Check every conflict before creating a directory or copying a file. This keeps a
# failed non-Force installation from leaving a partially updated exporter behind.
foreach ($sourceFile in $sourceFiles) {
    $destinationFile = Join-Path $destination $sourceFile.Name
    if (Test-Path -LiteralPath $destinationFile -PathType Container) {
        throw "The exporter destination is a directory, not a file: $destinationFile"
    }
    if ((Test-Path -LiteralPath $destinationFile -PathType Leaf) -and -not $Force) {
        $sourceHash = (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash
        $destinationHash = (Get-FileHash -LiteralPath $destinationFile -Algorithm SHA256).Hash
        if ($sourceHash -ne $destinationHash) {
            throw "$destinationFile has local changes. Re-run with -Force only if you intend to replace them."
        }
    }
}

$createdEditorDirectory = -not (Test-Path -LiteralPath $editorDirectory -PathType Container)
New-Item -ItemType Directory -Path $destination -Force | Out-Null
foreach ($sourceFile in $sourceFiles) {
    Copy-Item -LiteralPath $sourceFile.FullName -Destination (Join-Path $destination $sourceFile.Name) -Force
}

$gitRoot = $null
try {
    $resolvedGitRoot = (& git -C $project rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($resolvedGitRoot)) {
        $gitRoot = $resolvedGitRoot
    }
}
catch {
    $gitRoot = $null
}

if (-not [string]::IsNullOrWhiteSpace($gitRoot)) {
    $gitRoot = [System.IO.Path]::GetFullPath($gitRoot.Trim())
    $resolvedExcludePath = (& git -C $project rev-parse --git-path info/exclude 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($resolvedExcludePath)) {
        throw 'Git detected a worktree but could not resolve its local exclude file.'
    }
    $resolvedExcludePath = $resolvedExcludePath.Trim()
    $excludePath = if ([System.IO.Path]::IsPathRooted($resolvedExcludePath)) {
        [System.IO.Path]::GetFullPath($resolvedExcludePath)
    }
    else {
        [System.IO.Path]::GetFullPath((Join-Path $project $resolvedExcludePath))
    }
    $relativeExporter = (Get-PortableRelativePath -BasePath $gitRoot -TargetPath $destination).Replace('\', '/')
    $relativeExporterMeta = "$relativeExporter.meta"
    $relativeContext = (Get-PortableRelativePath -BasePath $gitRoot -TargetPath (Join-Path $project 'AgentContext')).Replace('\', '/')
    $entries = @("/$relativeExporter/", "/$relativeExporterMeta", "/$relativeContext/")
    if ($createdEditorDirectory) {
        $relativeEditorMeta = (Get-PortableRelativePath -BasePath $gitRoot -TargetPath "$editorDirectory.meta").Replace('\', '/')
        $entries += "/$relativeEditorMeta"
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $excludePath) -Force | Out-Null
    $existing = if (Test-Path -LiteralPath $excludePath) { Get-Content -LiteralPath $excludePath } else { @() }
    foreach ($entry in $entries) {
        if ($existing -notcontains $entry) {
            Add-Content -LiteralPath $excludePath -Value $entry
        }
    }
}
else {
    Write-Warning 'No Git worktree was detected. The exporter was installed, but no local ignore entries were added.'
}

Write-Host "Installed Unity Scene Context exporter to $destination"
if (-not [string]::IsNullOrWhiteSpace($gitRoot)) {
    Write-Host 'The exporter and generated AgentContext output are locally excluded so each developer can customize their workflow without affecting teammates.'
    Write-Host 'To share an exporter improvement, remove its local exclude entry, commit the intended source files, and open a pull request.'
}
Write-Host 'Open Unity, click or focus the Editor once, and wait for exporter-ready.json before submitting requests.'
