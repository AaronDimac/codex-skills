[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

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

$project = (Resolve-Path -LiteralPath $ProjectRoot).Path
foreach ($requiredDirectory in @('Assets', 'ProjectSettings')) {
    if (-not (Test-Path -LiteralPath (Join-Path $project $requiredDirectory) -PathType Container)) {
        throw "ProjectRoot is not a Unity project; missing $requiredDirectory at $project"
    }
}

$source = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\assets\unity\Editor\AgentContext'))
$destination = Join-Path $project 'Assets\Editor\AgentContext'
New-Item -ItemType Directory -Path $destination -Force | Out-Null

foreach ($sourceFile in Get-ChildItem -LiteralPath $source -Filter '*.cs' -File) {
    $destinationFile = Join-Path $destination $sourceFile.Name
    if ((Test-Path -LiteralPath $destinationFile) -and -not $Force) {
        $sourceHash = (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash
        $destinationHash = (Get-FileHash -LiteralPath $destinationFile -Algorithm SHA256).Hash
        if ($sourceHash -ne $destinationHash) {
            throw "$destinationFile has local changes. Re-run with -Force only if you intend to replace them."
        }
    }

    Copy-Item -LiteralPath $sourceFile.FullName -Destination $destinationFile -Force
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
    $excludePath = Join-Path $gitRoot '.git\info\exclude'
    $relativeExporter = (Get-PortableRelativePath -BasePath $gitRoot -TargetPath $destination).Replace('\', '/')
    $relativeContext = (Get-PortableRelativePath -BasePath $gitRoot -TargetPath (Join-Path $project 'AgentContext')).Replace('\', '/')
    $entries = @("/$relativeExporter/", "/$relativeContext/")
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
