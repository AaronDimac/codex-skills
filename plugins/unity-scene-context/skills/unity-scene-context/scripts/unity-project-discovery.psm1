#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking

function Get-SceneProjectCandidate {
    param([string]$Path)
    foreach ($name in @('Assets','Packages','ProjectSettings')) {
        [void](Assert-AgentPathWithinRoot -Root $Path -Path (Join-Path $Path $name))
        if (-not (Test-Path -LiteralPath (Join-Path $Path $name) -PathType Container)) { return $null }
    }
    [void](Assert-AgentPathWithinRoot -Root $Path -Path (Join-Path $Path 'ProjectSettings/ProjectVersion.txt'))
    [void](Assert-AgentPathWithinRoot -Root $Path -Path (Join-Path $Path 'Packages/manifest.json'))
    $version = Get-Content -Raw -LiteralPath (Join-Path $Path 'ProjectSettings/ProjectVersion.txt')
    $match = [regex]::Match($version, '(?m)^m_EditorVersion: (\d+\.\d+\.[^\s]+)\s*$')
    if (-not $match.Success) { throw "Cannot read the Unity Editor version at $Path." }
    $manifest = Get-Content -Raw -LiteralPath (Join-Path $Path 'Packages/manifest.json') | ConvertFrom-Json -AsHashtable
    if ($manifest.dependencies -isnot [Collections.IDictionary]) { throw "Package manifest requires a dependencies object at $Path." }
    [pscustomobject]@{ path=$Path; editorVersion=$match.Groups[1].Value }
}

function Find-SceneRepositoryProjects {
    param([Parameter(Mandatory)][string]$RepositoryRoot,
        [ValidateRange(0,2147483647)][int]$SearchDepth=[int]::MaxValue,
        [ValidateRange(1,100000)][int]$DirectoryBudget=10000,
        [string]$CancelPath)
    $root = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $RepositoryRoot).Path)
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw 'Select an existing repository folder.' }
    for ($cursor=$root; $cursor; $cursor=[IO.Path]::GetDirectoryName($cursor)) {
        if ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint) { throw "Linked repository paths are unsupported: $cursor" }
    }
    $candidates = [Collections.Generic.List[object]]::new()
    $issues = [Collections.Generic.List[string]]::new()
    $queue = [Collections.Generic.Queue[object]]::new()
    $queue.Enqueue(@{path=$root;depth=0})
    $skip = @('Assets','Packages','ProjectSettings','Library','Temp','.utmp','Logs','Obj','bin','Build','Builds','.git','.vs','node_modules','.venv')
    $visited = 0
    $complete = $true
    while ($queue.Count) {
        if ($CancelPath -and (Test-Path -LiteralPath $CancelPath)) { $complete=$false; $issues.Add('Discovery stopped. Choose a project explicitly or scan again.'); break }
        if ($visited -ge $DirectoryBudget) { $complete=$false; $issues.Add('Directory search limit reached. Choose a project explicitly.'); break }
        $item = $queue.Dequeue(); $visited++
        try {
            if ($item.path -ne $root) { [void](Assert-AgentPathWithinRoot -Root $root -Path $item.path) }
            $candidate = Get-SceneProjectCandidate $item.path
            # A confirmed project is a search boundary; queued sibling folders still need checking.
            if ($candidate) { $candidates.Add($candidate); continue }
        } catch { $issues.Add($_.Exception.Message) }
        try {
            # Enumerate lazily so a wide directory cannot exceed the queue budget.
            foreach ($path in [IO.Directory]::EnumerateDirectories($item.path)) {
                if ([IO.Path]::GetFileName($path) -in $skip) { continue }
                if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { $complete=$false; $issues.Add("Linked directory skipped: $path"); continue }
                if ([IO.File]::Exists((Join-Path $path 'pyvenv.cfg'))) { continue }
                if ($item.depth -ge $SearchDepth) { $complete=$false; $issues.Add("Depth limit reached at $($item.path)."); break }
                if ($visited + $queue.Count -ge $DirectoryBudget) { $complete=$false; $issues.Add('Directory search limit reached. Choose a project explicitly.'); break }
                $queue.Enqueue(@{path=$path;depth=$item.depth+1})
            }
        } catch { $complete=$false; $issues.Add("Cannot inspect $($item.path): $($_.Exception.Message)") }
    }
    [pscustomobject]@{ repositoryRoot=$root; candidates=@($candidates.ToArray() | Sort-Object path); complete=$complete; issues=@($issues.ToArray()); visitedDirectories=$visited }
}

Export-ModuleMember -Function Find-SceneRepositoryProjects, Get-SceneProjectCandidate
