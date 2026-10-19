#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()

Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
$uninstaller = Join-Path $PSScriptRoot '../scripts/uninstall-agent-skill.ps1'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('uninstaller fixture ' + [guid]::NewGuid().ToString('N'))
$script:assertions = 0

function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function New-RecordedFiles([string]$Root, [string]$MetadataPath, [string]$ExcludePath, [string]$ExcludeEntry) {
    New-Item -ItemType Directory -Force -Path $Root, (Split-Path $MetadataPath), (Split-Path $ExcludePath) | Out-Null
    Set-Content -LiteralPath (Join-Path $Root 'unchanged.txt') -Value 'installed content'
    Set-Content -LiteralPath (Join-Path $Root 'customized.txt') -Value 'installed content'
    $managedFiles = @(foreach ($name in @('unchanged.txt', 'customized.txt')) {
        @{ path = $name; sha256 = (Get-FileHash -LiteralPath (Join-Path $Root $name) -Algorithm SHA256).Hash }
    })
    @{
        managedFiles = $managedFiles
        excludePath = $ExcludePath
        addedExcludeEntries = @($ExcludeEntry)
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $MetadataPath
    Add-Content -LiteralPath $ExcludePath -Value $ExcludeEntry
    Set-Content -LiteralPath (Join-Path $Root 'customized.txt') -Value 'local customization'
    Set-Content -LiteralPath (Join-Path $Root 'unknown.txt') -Value 'unknown local addition'
    [pscustomobject]@{ Root = $Root; MetadataPath = $MetadataPath }
}

function Get-FixtureSnapshot([string]$Root) {
    # Include directories and file hashes so preview checks catch structural changes too.
    $entries = @(Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName | ForEach-Object {
        $relative = [IO.Path]::GetRelativePath($Root, $_.FullName)
        if ($_.PSIsContainer) { "directory:$relative" }
        else { "file:${relative}:$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)" }
    })
    $entries -join "`n"
}

New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    foreach ($forceRemoval in @($false, $true)) {
        $workspace = Join-Path $testRoot "combined-$forceRemoval"
        $exclude = Join-Path $workspace '.git/info/exclude'
        New-Item -ItemType Directory -Force -Path (Split-Path $exclude) | Out-Null
        Set-Content -LiteralPath $exclude -Value '# local exclusions', '/keep-local/'
        $skillRoot = Join-Path $workspace '.agents/skills/fixture-skill'
        $exporterRoot = Join-Path $workspace 'Assets/Editor/AgentContext'
        $contextRoot = Join-Path $workspace 'Library/AgentContext'
        $records = @(
            New-RecordedFiles $skillRoot (Join-Path $skillRoot '.agent-skill-installation.json') $exclude '/.agents/skills/fixture-skill/'
            New-RecordedFiles $exporterRoot (Join-Path $contextRoot '.agent-project-installation.json') $exclude '/Assets/Editor/AgentContext/'
        )
        Set-Content -LiteralPath (Join-Path $contextRoot 'snapshot.json') -Value '{}'
        $arguments = @{
            Name = 'fixture-skill'; Provider = 'Agents'; Scope = 'Workspace'; RepoRoot = $workspace
            RemoveProjectSetup = $true; UnityProjectRoot = $workspace; Force = $forceRemoval
            Confirm = $false
        }
        $before = Get-FixtureSnapshot $workspace
        & $uninstaller @arguments -WhatIf | Out-Null
        Assert-True ((Get-FixtureSnapshot $workspace) -ceq $before) 'Preview preserves all skill and project files, directories, metadata, and exclusions'

        & $uninstaller @arguments | Out-Null
        foreach ($record in $records) {
            Assert-True (-not (Test-Path -LiteralPath $record.MetadataPath)) 'Removal completes metadata cleanup'
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $record.Root 'unchanged.txt'))) 'Unchanged recorded file is removed'
            Assert-True ((Test-Path -LiteralPath (Join-Path $record.Root 'customized.txt')) -eq (-not $forceRemoval)) 'Customized recorded file requires Force for removal'
            if (-not $forceRemoval) {
                Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $record.Root 'customized.txt')).Trim() -ceq 'local customization') 'Preserved customization retains its content'
            }
            Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $record.Root 'unknown.txt')).Trim() -ceq 'unknown local addition') 'Unknown local file remains intact'
        }
        Assert-True ((@(Get-Content -LiteralPath $exclude) -join "`n") -ceq "# local exclusions`n/keep-local/") 'Only installer-added skill and project exclusions are removed'
        Assert-True (Test-Path -LiteralPath (Join-Path $contextRoot 'snapshot.json')) 'Project setup removal preserves generated context by default'
    }

    $allWorkspace = Join-Path $testRoot 'all-providers'
    $allExclude = Join-Path $allWorkspace '.git/info/exclude'
    New-Item -ItemType Directory -Force -Path (Split-Path $allExclude) | Out-Null
    Set-Content -LiteralPath $allExclude -Value '/keep-local/'
    $allRecords = @(foreach ($providerDirectory in @('.agents', '.claude')) {
        $root = Join-Path $allWorkspace "$providerDirectory\skills\fixture-skill"
        New-RecordedFiles $root (Join-Path $root '.agent-skill-installation.json') $allExclude "/$providerDirectory/skills/fixture-skill/"
    })
    $allArguments = @{ Name = 'fixture-skill'; Provider = 'All'; Scope = 'Workspace'; RepoRoot = $allWorkspace; Confirm = $false }
    $before = Get-FixtureSnapshot $allWorkspace
    & $uninstaller @allArguments -WhatIf | Out-Null
    Assert-True ((Get-FixtureSnapshot $allWorkspace) -ceq $before) 'All-provider preview preserves both installations'
    & $uninstaller @allArguments | Out-Null
    foreach ($record in $allRecords) {
        Assert-True (-not (Test-Path -LiteralPath $record.MetadataPath)) 'All-provider removal completes both metadata cleanups'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $record.Root 'unchanged.txt'))) 'All-provider removal removes recorded files in both installations'
    }
    Assert-True ((Get-Content -Raw -LiteralPath $allExclude).Trim() -ceq '/keep-local/') 'All-provider removal cleans both sets of exclusions'

    $before = Get-FixtureSnapshot $allWorkspace
    $warnings = @()
    & $uninstaller @allArguments -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
    Assert-True ($warnings.Count -eq 2 -and @($warnings | Where-Object { $_ -notmatch 'No installation metadata found' }).Count -eq 0) 'Missing metadata warns for both installations'
    Assert-True ((Get-FixtureSnapshot $allWorkspace) -ceq $before) 'Missing metadata preserves unmanaged files and exclusions'

    Write-Host "Uninstaller regression suite passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($resolvedTestRoot.StartsWith($resolvedTemp, (Get-AgentPathComparison)) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
