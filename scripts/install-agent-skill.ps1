<##
.SYNOPSIS
Installs a published skill for a Codex provider.

.PARAMETER RepoRoot
The repository root that should receive a workspace-scoped install. This is
the folder containing the repository's .git directory. In GitHub Desktop,
right-click the repository name and choose "Copy repo path".

.PARAMETER Scope
Use Workspace to install only in RepoRoot, or User to install for all repositories.

.EXAMPLE
.\scripts\install-agent-skill.ps1 -Name unity-scene-context -Provider Codex -Scope Workspace -RepoRoot 'C:\src\my-repo'
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')]
    [string]$Name,

    [Parameter(Mandatory = $true)]
    [ValidateSet('Codex', 'Claude', 'Gemini', 'Copilot', 'Cursor', 'OpenCode', 'Agents', 'All')]
    [string]$Provider,

    [ValidateSet('User', 'Workspace')]
    [string]$Scope = 'User',

    [string]$RepoRoot,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Get-SkillSource {
    param([Parameter(Mandatory = $true)][string]$SkillName)

    $repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $matches = @(Get-ChildItem -LiteralPath (Join-Path $repositoryRoot 'plugins') -Directory |
        ForEach-Object { Join-Path $_.FullName ("skills\{0}" -f $SkillName) } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'SKILL.md') -PathType Leaf })

    if ($matches.Count -eq 0) {
        throw "No published skill named '$SkillName' was found under plugins/*/skills/."
    }
    if ($matches.Count -gt 1) {
        throw "More than one published skill is named '$SkillName'; installation is ambiguous."
    }

    $source = [System.IO.Path]::GetFullPath($matches[0])
    $pluginRoot = Split-Path -Parent (Split-Path -Parent $source)
    $manifestPath = Join-Path $pluginRoot '.codex-plugin\plugin.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "The skill's source plugin has no .codex-plugin/plugin.json manifest: $pluginRoot"
    }

    $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    return [PSCustomObject]@{
        Source = $source
        PluginName = [string]$manifest.name
        PluginVersion = [string]$manifest.version
        Repository = [string]$manifest.repository
    }
}

function Get-SkillsRoot {
    param(
        [Parameter(Mandatory = $true)][string]$ProviderName,
        [Parameter(Mandatory = $true)][string]$InstallScope,
        [string]$Workspace
    )

    if ($InstallScope -eq 'Workspace') {
        if ([string]::IsNullOrWhiteSpace($Workspace)) {
            throw 'RepoRoot is required when Scope is Workspace.'
        }

        $base = (Resolve-Path -LiteralPath $Workspace).Path
        switch ($ProviderName) {
            'Claude' { return Join-Path $base '.claude\skills' }
            'Gemini' { return Join-Path $base '.gemini\skills' }
            'Copilot' { return Join-Path $base '.github\skills' }
            'Cursor' { return Join-Path $base '.cursor\skills' }
            'OpenCode' { return Join-Path $base '.opencode\skills' }
            { $_ -in @('Codex', 'Agents') } { return Join-Path $base '.agents\skills' }
            default { throw "Unsupported provider: $ProviderName" }
        }
    }

    $profile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if ([string]::IsNullOrWhiteSpace($profile)) {
        throw 'Could not resolve the current user profile directory.'
    }

    switch ($ProviderName) {
        'Codex' { return Join-Path $profile '.agents\skills' }
        'Claude' { return Join-Path $profile '.claude\skills' }
        'Gemini' { return Join-Path $profile '.gemini\skills' }
        'Copilot' { return Join-Path $profile '.copilot\skills' }
        'Cursor' { return Join-Path $profile '.cursor\skills' }
        'OpenCode' { return Join-Path $profile '.config\opencode\skills' }
        'Agents' { return Join-Path $profile '.agents\skills' }
        default { throw "Unsupported provider: $ProviderName" }
    }
}

function Test-SkillDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$AllowOverwrite
    )

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        throw "The destination is a file, not a skill directory: $Destination"
    }

    foreach ($sourceFile in Get-ChildItem -LiteralPath $Source -File -Recurse) {
        $relativePath = $sourceFile.FullName.Substring($Source.Length).TrimStart('\', '/')
        $destinationFile = Join-Path $Destination $relativePath
        if (Test-Path -LiteralPath $destinationFile -PathType Container) {
            throw "The destination is a directory, not a skill file: $destinationFile"
        }
        $destinationParent = Split-Path -Parent $destinationFile
        while ($destinationParent.Length -gt $Destination.Length) {
            if (Test-Path -LiteralPath $destinationParent -PathType Leaf) {
                throw "The destination contains a file where a directory is required: $destinationParent"
            }
            $destinationParent = Split-Path -Parent $destinationParent
        }
        if ((Test-Path -LiteralPath $destinationFile -PathType Leaf) -and -not $AllowOverwrite) {
            $sourceHash = (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash
            $destinationHash = (Get-FileHash -LiteralPath $destinationFile -Algorithm SHA256).Hash
            if ($sourceHash -ne $destinationHash) {
                throw "$destinationFile has local changes. Re-run with -Force only if you intend to replace them."
            }
        }
    }
}

function Install-SkillDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][object]$Metadata
    )

    if (-not $PSCmdlet.ShouldProcess($Destination, "Install skill '$Name'")) {
        return
    }

    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    foreach ($sourceFile in Get-ChildItem -LiteralPath $Source -File -Recurse) {
        $relativePath = $sourceFile.FullName.Substring($Source.Length).TrimStart('\', '/')
        $destinationFile = Join-Path $Destination $relativePath
        New-Item -ItemType Directory -Path (Split-Path -Parent $destinationFile) -Force | Out-Null
        Copy-Item -LiteralPath $sourceFile.FullName -Destination $destinationFile -Force
    }

    $metadataPath = Join-Path $Destination '.agent-skill-installation.json'
    $metadataJson = [PSCustomObject]@{
        schemaVersion = '1.0'
        skillName = $Name
        pluginName = $Metadata.PluginName
        pluginVersion = $Metadata.PluginVersion
        repository = $Metadata.Repository
        sourcePath = "plugins/$($Metadata.PluginName)/skills/$Name"
    } | ConvertTo-Json
    [System.IO.File]::WriteAllText($metadataPath, $metadataJson + [Environment]::NewLine)
}

$package = Get-SkillSource -SkillName $Name
$providers = if ($Provider -eq 'All') { @('Agents', 'Claude') } else { @($Provider) }
$destinations = @{}
foreach ($providerName in $providers) {
    $skillsRoot = Get-SkillsRoot -ProviderName $providerName -InstallScope $Scope -Workspace $RepoRoot
    $destination = [System.IO.Path]::GetFullPath((Join-Path $skillsRoot $Name))
    if (-not $destinations.ContainsKey($destination)) {
        $destinations[$destination] = New-Object System.Collections.Generic.List[string]
    }
    $destinations[$destination].Add($providerName)
}

# Check every destination before changing any of them. In particular, an All
# installation must not update one copy and then fail on a customized second copy.
foreach ($entry in $destinations.GetEnumerator()) {
    Test-SkillDirectory -Source $package.Source -Destination $entry.Key -AllowOverwrite:$Force
}

foreach ($entry in $destinations.GetEnumerator()) {
    Install-SkillDirectory -Source $package.Source -Destination $entry.Key -Metadata $package
    Write-Host ("Installed {0} for {1} at {2}" -f $Name, ($entry.Value -join ', '), $entry.Key)
}
