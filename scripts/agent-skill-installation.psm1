#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'

function Get-AgentSkillsRoot {
    param([ValidateSet('Codex','Claude','Gemini','Copilot','Cursor','OpenCode','Agents')][string]$Provider,
        [ValidateSet('User','Workspace')][string]$Scope, [string]$Workspace)
    if ($Scope -eq 'Workspace') {
        if (-not $Workspace -or -not (Test-Path -LiteralPath $Workspace -PathType Container)) { throw 'Select an existing workspace folder.' }
        $base = ConvertTo-AgentFullPath ((Resolve-Path -LiteralPath $Workspace).Path)
        $relative = switch ($Provider) {
            Claude { '.claude/skills' }; Gemini { '.gemini/skills' }; Copilot { '.github/skills' }
            Cursor { '.cursor/skills' }; OpenCode { '.opencode/skills' }; default { '.agents/skills' }
        }
    } else {
        $base = ConvertTo-AgentFullPath ([Environment]::GetFolderPath('UserProfile'))
        $relative = switch ($Provider) {
            Claude { '.claude/skills' }; Gemini { '.gemini/skills' }; Copilot { '.copilot/skills' }
            Cursor { '.cursor/skills' }; OpenCode { '.config/opencode/skills' }; default { '.agents/skills' }
        }
    }
    [IO.Path]::GetFullPath((Join-Path $base $relative))
}

function Get-AgentSkillSource {
    param([string]$RepositoryRoot, [string]$SkillName)
    $matches = @(Get-ChildItem -LiteralPath (Join-Path $RepositoryRoot 'plugins') -Directory | ForEach-Object {
        $candidate = Join-Path $_.FullName "skills/$SkillName"
        if (Test-Path -LiteralPath (Join-Path $candidate 'SKILL.md') -PathType Leaf) { $candidate }
    })
    if ($matches.Count -eq 0) { throw "No published skill named '$SkillName' was found under plugins/*/skills/." }
    if ($matches.Count -gt 1) { throw "More than one published skill is named '$SkillName'; installation is ambiguous." }
    $source = ConvertTo-AgentFullPath $matches[0]
    $pluginRoot = Split-Path (Split-Path $source -Parent) -Parent
    $manifestPath = Join-Path $pluginRoot '.codex-plugin/plugin.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "The skill's source plugin has no manifest: $pluginRoot" }
    $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    $displayName = if ($manifest.interface.displayName) { [string]$manifest.interface.displayName } else { $SkillName }
    [pscustomobject]@{ Name=$SkillName; DisplayName=$displayName; Description=[string]$manifest.description; Source=$source; PluginName=[string]$manifest.name; PluginVersion=[string]$manifest.version; Repository=[string]$manifest.repository }
}

function Get-AgentInstallableSkill([string]$RepositoryRoot) {
    $names = @(Get-ChildItem -LiteralPath (Join-Path $RepositoryRoot 'plugins') -Directory | ForEach-Object {
        $directory = Join-Path $_.FullName 'skills'
        if (Test-Path -LiteralPath $directory -PathType Container) { Get-ChildItem -LiteralPath $directory -Directory }
    } | Where-Object {
        $_.Name -cmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') -PathType Leaf)
    } | Select-Object -ExpandProperty Name | Sort-Object -Unique)
    foreach ($name in $names) {
        try { Get-AgentSkillSource -RepositoryRoot $RepositoryRoot -SkillName $name }
        catch { Write-Warning $_.Exception.Message }
    }
}

function Get-AgentSkillDestination {
    param([string]$Name, [string]$Provider, [string]$Scope, [string]$Workspace)
    $skillsRoot = Get-AgentSkillsRoot -Provider $Provider -Scope $Scope -Workspace $Workspace
    $installRoot = if ($Scope -eq 'Workspace') { ConvertTo-AgentFullPath $Workspace }
        else { ConvertTo-AgentFullPath ([Environment]::GetFolderPath('UserProfile')) }
    Assert-AgentPathWithinRoot -Root $installRoot -Path (Join-Path $skillsRoot $Name)
}

function Assert-AgentPlainPath {
    param([string]$Path)
    $cursor = [IO.Path]::GetFullPath($Path)
    $initial=$cursor
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and -not ($IsMacOS -and $cursor -cin @('/var','/tmp','/etc'))) { throw "Linked paths are not supported by the installer: $cursor" }
            if($cursor -ne $initial -and -not $item.PSIsContainer){throw "An installation parent is a file: $cursor"}
        }
        $parent = Split-Path -Parent $cursor
        if ($parent -eq $cursor) { break }
        $cursor = $parent
    }
}

function Get-AgentContainedPath {
    param([string]$Root, [string]$Relative)
    if ([IO.Path]::IsPathRooted($Relative) -or [string]::IsNullOrWhiteSpace($Relative) -or $Relative.Contains(':')) { throw "Invalid relative installation path: $Relative" }
    $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $path = [IO.Path]::GetFullPath((Join-Path $Root $Relative))
    if (-not $path.StartsWith($prefix, (Get-AgentPathComparison))) { throw "Installation path escapes its root: $Relative" }
    Assert-AgentPlainPath $path
    Assert-AgentPathWithinRoot -Root $Root -Path $path
}

function Get-AgentHash {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
    if (Test-Path -LiteralPath $Path) { return 'directory' }
    return $null
}

function Get-AgentGitExclude {
    param([string]$Workspace)
    if(-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)){return $null}
    $oldPreference=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{
        $top=& git -C $Workspace rev-parse --show-toplevel 2>$null
        if($LASTEXITCODE -ne 0 -or -not $top){return $null}
        $path=[string](& git -C $Workspace rev-parse --git-path info/exclude 2>$null)
        if($LASTEXITCODE -ne 0 -or -not $path){throw 'Cannot resolve the local Git exclude file.'}
        if(-not [IO.Path]::IsPathRooted($path)){$path=Join-Path $Workspace $path}
        $path=[IO.Path]::GetFullPath($path.Trim());Assert-AgentPlainPath $path
        if(Test-Path -LiteralPath $path -PathType Container){throw 'Local Git exclude location is a directory.'}
        return $path
    }finally{$ErrorActionPreference=$oldPreference}
}

function Get-AgentFilePlan {
    param([string]$Source, [string]$Destination, [string]$MetadataPath,
        [switch]$TopLevelCSharp, [switch]$AllowManagedUpdates, [switch]$VisibleSourceOnly)
    Assert-AgentPlainPath $Source
    Assert-AgentPlainPath $Destination
    Assert-AgentPlainPath $MetadataPath
    if (Test-Path -LiteralPath $Destination -PathType Leaf) { throw "Destination is a file: $Destination" }
    $recorded = [Collections.Hashtable]::new((Get-AgentPathComparer))
    if (Test-Path -LiteralPath $MetadataPath -PathType Leaf) {
        $metadata = Get-Content -Raw -LiteralPath $MetadataPath | ConvertFrom-Json
        foreach ($entry in @($metadata.managedFiles)) {
            if (-not $entry) { continue }
            $null = Get-AgentContainedPath $Destination ([string]$entry.path)
            if ($entry.sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw "Invalid managed-file hash in $MetadataPath" }
            $recorded[[string]$entry.path.Replace('\','/')] = [string]$entry.sha256
        }
    }
    $files = if ($TopLevelCSharp) { @(Get-ChildItem -LiteralPath $Source -Filter '*.cs' -File | Sort-Object Name) }
        else { @(Get-ChildItem -LiteralPath $Source -File -Recurse -Force:(-not $VisibleSourceOnly) | Sort-Object FullName) }
    $seen = [Collections.Hashtable]::new((Get-AgentPathComparer))
    foreach ($file in $files) {
        Assert-AgentPlainPath $file.FullName
        $relative = [IO.Path]::GetRelativePath($Source, $file.FullName).Replace('\','/')
        $target = Get-AgentContainedPath $Destination $relative
        $sourceHash = Get-AgentHash $file.FullName
        $targetHash = Get-AgentHash $target
        $state = if ($targetHash -eq 'directory') { 'blocked' } elseif (-not $targetHash) { 'new' }
            elseif ($targetHash -eq $sourceHash) { 'same' }
            elseif ($AllowManagedUpdates -and $recorded.ContainsKey($relative) -and $targetHash -eq $recorded[$relative]) { 'update' }
            else { 'conflict' }
        $seen[$relative] = $true
        [pscustomobject][ordered]@{ path=$target; relative=$relative; source=$file.FullName; sourceHash=$sourceHash; targetHash=$targetHash; state=$state }
    }
    foreach ($relative in @($recorded.Keys | Sort-Object)) {
        if ($seen.ContainsKey($relative)) { continue }
        $target = Get-AgentContainedPath $Destination $relative
        $actual = Get-AgentHash $target
        if (-not $actual) { continue }
        $state = if ($actual -eq 'directory') { 'blocked' } elseif ($actual -eq $recorded[$relative]) { 'obsolete' } else { 'conflict' }
        [pscustomobject][ordered]@{ path=$target; relative=$relative; source=$null; sourceHash=$null; targetHash=$actual; state=$state }
    }
}

Export-ModuleMember -Function Get-AgentPowerShellPath, Get-AgentPathComparison, Get-AgentPathComparer, ConvertTo-AgentFullPath, Test-AgentPathEqual, Assert-AgentPathWithinRoot, Get-AgentSkillsRoot, Get-AgentSkillSource, Get-AgentInstallableSkill, Get-AgentSkillDestination, Assert-AgentPlainPath, Get-AgentContainedPath, Get-AgentHash, Get-AgentFilePlan, Get-AgentGitExclude
