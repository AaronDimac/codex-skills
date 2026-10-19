#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()

Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
$assertions = 0
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('unity-dependency-free-' + [guid]::NewGuid().ToString('N'))
$controlRoot = Join-Path $testRoot 'control'
$nonGitRoot = Join-Path $testRoot 'non-git-project'
$gitRoot = Join-Path $testRoot 'git-project'
$skillRoot = Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context'
$scriptsRoot = Join-Path $skillRoot 'scripts'
$pwshPath = Get-AgentPowerShellPath
$gitCommand = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
$gitPath = $gitCommand.Source
$gitDirectory = Split-Path -Parent $gitPath
$systemDirectory = if ($IsWindows) { Join-Path $env:SystemRoot 'System32' } else { $null }
$childRunner = Join-Path $controlRoot 'invoke-helper.ps1'

function Check($Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
}

function Invoke-Git([string]$Root, [string[]]$Arguments) {
    $output = & $script:gitPath -C $Root @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $($output | Out-String)" }
    return @($output)
}

function New-UnityAsset([int]$Count) {
    return @"
%YAML 1.1
%TAG !u! tag:unity3d.com,2011:
--- !u!1 &100
GameObject:
  m_Name: Root
  m_IsActive: 1
  m_Component:
  - component: {fileID: 200}
--- !u!4 &200
Transform:
  m_GameObject: {fileID: 100}
  m_Father: {fileID: 0}
  m_LocalPosition: {x: 0, y: 0, z: 0}
--- !u!114 &300
MonoBehaviour:
  m_GameObject: {fileID: 100}
  m_Script: {fileID: 11500000, guid: abcdefabcdefabcdefabcdefabcdefab, type: 3}
  count: $Count
  target: {fileID: 100}
  values: [1, 2, 3]
  clicked:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 100}
        m_MethodName: OnPressed
        m_Mode: 1
"@
}

function New-IdentityAsset([string]$FileId, [int]$Active) {
    return @"
%YAML 1.1
%TAG !u! tag:unity3d.com,2011:
--- !u!1 &$FileId
GameObject:
  m_Name: Identity
  m_IsActive: $Active
"@
}

function Get-AuthoredHashes([string]$Root) {
    $paths = @(
        'Assets/Main.unity',
        'Assets/Identity.prefab',
        'Assets/Large.asset',
        'Assets/Bad.asset',
        'Packages/manifest.json',
        'Packages/packages-lock.json',
        'ProjectSettings/ProjectVersion.txt'
    )
    $result = [ordered]@{}
    foreach ($relative in $paths) {
        $path = Join-Path $Root $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $result[$relative] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        }
    }
    return $result
}

function Get-ObjectDatabaseState([string]$GitDirectoryPath) {
    $objects = Join-Path $GitDirectoryPath 'objects'
    if (-not (Test-Path -LiteralPath $objects -PathType Container)) { return @() }
    return @(
        Get-ChildItem -LiteralPath $objects -File -Recurse | Sort-Object FullName | ForEach-Object {
            $relative = $_.FullName.Substring($objects.Length).TrimStart('\', '/')
            "$relative|$($_.Length)|$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)"
        }
    )
}

function Get-GitState([string]$Root) {
    $gitDirectoryText = (Invoke-Git $Root @('rev-parse', '--absolute-git-dir') | Out-String).Trim()
    $indexPath = Join-Path $gitDirectoryText 'index'
    $headPath = Join-Path $gitDirectoryText 'HEAD'
    $refs = (Invoke-Git $Root @('show-ref', '--head') | Out-String)
    $stages = (Invoke-Git $Root @('ls-files', '--stage') | Out-String)
    return [ordered]@{
        refs = $refs
        head = if (Test-Path -LiteralPath $headPath) { (Get-FileHash -LiteralPath $headPath -Algorithm SHA256).Hash } else { $null }
        index = if (Test-Path -LiteralPath $indexPath) { (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash } else { $null }
        stages = $stages
        objects = @(Get-ObjectDatabaseState $gitDirectoryText)
    }
}

function Invoke-ContextHelper([string]$ProjectRoot, [string]$HelperName, [hashtable]$Options, [switch]$WithGit) {
    $pathParts = @(@($script:systemDirectory, (Split-Path -Parent $script:pwshPath)) | Where-Object { $_ })
    if ($WithGit) { $pathParts += $script:gitDirectory }
    $controlledPath = $pathParts -join [IO.Path]::PathSeparator
    $env:USC_TEST_PROJECT = $ProjectRoot
    $env:USC_TEST_HELPER = $HelperName
    $env:USC_TEST_OPTIONS = ConvertTo-Json -InputObject $Options -Depth 20 -Compress
    $env:USC_TEST_SKILL = $script:skillRoot
    $env:USC_TEST_EXPECT_GIT = if ($WithGit) { '1' } else { '0' }
    $env:USC_TEST_CONTROL = $script:controlRoot

    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $script:pwshPath
    $start.WorkingDirectory = $script:controlRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add('-NoLogo')
    $start.ArgumentList.Add('-NoProfile')
    $start.ArgumentList.Add('-File')
    $start.ArgumentList.Add($script:childRunner)
    $start.Environment['PATH'] = $controlledPath
    foreach ($name in @('USC_TEST_PROJECT', 'USC_TEST_HELPER', 'USC_TEST_OPTIONS', 'USC_TEST_SKILL', 'USC_TEST_EXPECT_GIT', 'USC_TEST_CONTROL')) {
        $start.Environment[$name] = [Environment]::GetEnvironmentVariable($name)
    }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    try {
        [void]$process.Start()
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            $process.Kill()
            throw "Child PowerShell timed out running $HelperName"
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult().Trim()
        $stderr = $stderrTask.GetAwaiter().GetResult().Trim()
        if ($process.ExitCode -ne 0) { throw "Child PowerShell failed running $HelperName ($($process.ExitCode)): $stderr`n$stdout" }
        try { return $stdout | ConvertFrom-Json -AsHashtable } catch { throw "Child PowerShell did not return JSON for $HelperName`: $stdout`n$stderr" }
    }
    finally {
        $process.Dispose()
        foreach ($name in @('USC_TEST_PROJECT', 'USC_TEST_HELPER', 'USC_TEST_OPTIONS', 'USC_TEST_SKILL', 'USC_TEST_EXPECT_GIT', 'USC_TEST_CONTROL')) {
            Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
        }
    }
}

function Assert-AuthoredFilesUnchanged([string]$Root, [System.Collections.IDictionary]$Expected) {
    $after = Get-AuthoredHashes $Root
    Check ((ConvertTo-Json $after -Depth 10 -Compress) -ceq (ConvertTo-Json $Expected -Depth 10 -Compress)) 'Context helper changed an authored asset, package manifest/lock, or project version file'
}

function Assert-GitStateUnchanged([string]$Root, [System.Collections.IDictionary]$Expected) {
    $after = Get-GitState $Root
    Check ((ConvertTo-Json $after -Depth 10 -Compress) -ceq (ConvertTo-Json $Expected -Depth 10 -Compress)) 'Context helper changed Git refs, index/stages, or permanent objects'
}

try {
    [void](New-Item -ItemType Directory -Path $controlRoot -Force)
    foreach ($root in @($nonGitRoot, $gitRoot)) {
        foreach ($name in @('Assets', 'Packages', 'ProjectSettings')) {
            [void](New-Item -ItemType Directory -Path (Join-Path $root $name) -Force)
        }
        Write-Utf8 (Join-Path $root 'Packages/manifest.json') '{"dependencies":{"com.unity.test-framework":"1.1.33"}}'
        Write-Utf8 (Join-Path $root 'Packages/packages-lock.json') '{"dependencies":{"com.unity.test-framework":{"version":"1.1.33"}}}'
        Write-Utf8 (Join-Path $root 'ProjectSettings/ProjectVersion.txt') "m_EditorVersion: 6000.0.47f1`n"
        Write-Utf8 (Join-Path $root 'Assets/Main.unity') (New-UnityAsset 1)
        Write-Utf8 (Join-Path $root 'Assets/Identity.prefab') (New-IdentityAsset '10' 1)
    }

    # The child is launched from a neutral directory with a PATH that excludes both Git and Unity CLI.
    @'
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $env:USC_TEST_SKILL 'scripts/agent-platform.psm1') -DisableNameChecking
if (Get-Command $(if ($IsWindows) { 'unity.exe' } else { 'unity' }) -CommandType Application -ErrorAction SilentlyContinue) { throw 'Unity CLI unexpectedly visible in the controlled child PATH' }
$git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue
if ($env:USC_TEST_EXPECT_GIT -eq '1' -and -not $git) { throw 'Git fixture expected git.exe in controlled child PATH' }
if ($env:USC_TEST_EXPECT_GIT -eq '0' -and $git) { throw 'No-Git fixture unexpectedly resolved git.exe' }
$location = [IO.Path]::GetFullPath((Get-Location).Path).TrimEnd('\', '/')
$project = [IO.Path]::GetFullPath($env:USC_TEST_PROJECT).TrimEnd('\', '/')
if ($location.StartsWith($project, (Get-AgentPathComparison))) { throw 'Child working directory must remain outside the Unity project' }
$scriptPath = Join-Path $env:USC_TEST_SKILL ('scripts/' + $env:USC_TEST_HELPER)
$options = ConvertFrom-Json -InputObject $env:USC_TEST_OPTIONS -AsHashtable
$options.UnityProjectRoot = $project
$result = & $scriptPath @options
if ($result -isnot [string]) { throw 'Context helper returned no serialized JSON string' }
[Console]::Out.WriteLine($result)
'@ | Set-Content -LiteralPath $childRunner -Encoding utf8NoBOM

    $nonGitMain = Join-Path $nonGitRoot 'Assets/Main.unity'
    $nonGitBaseline = Get-AuthoredHashes $nonGitRoot
    Check (-not (Test-Path -LiteralPath (Join-Path $nonGitRoot 'Assets/Editor/AgentContext'))) 'Offline fixture must start without an exporter installation'
    Check (-not (Test-Path -LiteralPath (Join-Path $nonGitRoot 'Library/AgentContext'))) 'Offline fixture must start without exporter runtime state'

    $inspection = Invoke-ContextHelper $nonGitRoot 'invoke-unity-asset-context.ps1' @{ AssetPath = 'Assets/Main.unity'; QueryJson = '{"identities":["300"],"fieldPaths":["count"]}' }
    Check ($inspection.success -and $inspection.coverage -eq 'complete' -and $inspection.provider -eq 'offline-exact') 'Non-Git saved inspection should succeed offline'
    Check ($inspection.source.kind -eq 'worktree' -and $inspection.source.exists -and $inspection.source.sha256 -eq (Get-FileHash -LiteralPath $nonGitMain -Algorithm SHA256).Hash.ToLowerInvariant()) 'Worktree provenance should identify the exact authored bytes'
    Check ($inspection.source.revision -eq $null -and $inspection.source.blobSha -eq $null) 'Non-Git provenance should not invent a Git revision or blob'
    Check ($inspection.groups[0].properties[0].property -eq 'count' -and $inspection.groups[0].properties[0].data.value -eq 1) 'Focused local field projection should return the authored value'
    Assert-AuthoredFilesUnchanged $nonGitRoot $nonGitBaseline

    $referenceProjection = Invoke-ContextHelper $nonGitRoot 'invoke-unity-asset-context.ps1' @{ AssetPath = 'Assets/Main.unity'; QueryJson = '{"identities":["300"],"projections":["references"]}' }
    $referenceValues = @($referenceProjection.groups[0].properties | ForEach-Object { $_.data })
    Check ($referenceProjection.success -and @($referenceValues | Where-Object { $_.state -eq 'reference' -and $_.resolution -eq 'local' }).Count -gt 0) 'Local references should resolve without Git, Editor, or Pipeline'
    Assert-AuthoredFilesUnchanged $nonGitRoot $nonGitBaseline

    $events = Invoke-ContextHelper $nonGitRoot 'invoke-unity-asset-context.ps1' @{ AssetPath = 'Assets/Main.unity'; QueryJson = '{"identities":["300"],"projections":["events"]}' }
    $listener = $events.groups[0].properties | Where-Object { $_.data.state -eq 'event' } | Select-Object -First 1
    Check ($events.success -and $null -ne $listener) 'UnityEvent projection should work without Git, Editor, or Pipeline'
    Check ($listener.data.m_MethodName.value -eq 'OnPressed') 'UnityEvent projection should retain the listener method'
    Check ($listener.data.m_Target.resolution -eq 'local' -and $listener.data.m_Target.target.name -eq 'Root') 'UnityEvent projection should resolve its local target identity and name'
    Assert-AuthoredFilesUnchanged $nonGitRoot $nonGitBaseline

    Write-Utf8 (Join-Path $nonGitRoot 'Assets/Bad.asset') "--- !u!114 &1`nMonoBehaviour:`n  alias: *unsupported`n"
    $nonGitBaseline = Get-AuthoredHashes $nonGitRoot
    $malformed = Invoke-ContextHelper $nonGitRoot 'invoke-unity-asset-context.ps1' @{ AssetPath = 'Assets/Bad.asset' }
    Check (-not $malformed.success -and $malformed.coverage -eq 'incomplete' -and (@($malformed.errors).Count -gt 0 -or @($malformed.warnings).Count -gt 0)) 'Unsupported YAML must report incomplete analysis rather than valid empty context'
    Assert-AuthoredFilesUnchanged $nonGitRoot $nonGitBaseline

    $large = New-Object Text.StringBuilder
    for ($i = 1; $i -le 250; $i++) {
        [void]$large.Append("--- !u!1 &$i`nGameObject:`n  m_Name: Object-$i-" + ('x' * 80) + "`n  m_IsActive: 1`n")
    }
    Write-Utf8 (Join-Path $nonGitRoot 'Assets/Large.asset') $large.ToString()
    $nonGitBaseline = Get-AuthoredHashes $nonGitRoot
    $bounded = Invoke-ContextHelper $nonGitRoot 'invoke-unity-asset-context.ps1' @{ AssetPath = 'Assets/Large.asset'; MaxOutputBytes = 2048 }
    Check ($bounded.success -and $bounded.coverage -eq 'partial' -and $bounded.omissions.groups -gt 0) 'Output budget should preserve valid JSON and exact omission coverage'
    Check ([Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $bounded -Depth 90 -Compress)) -le 2048) 'Bounded inspection must remain within the requested JSON byte budget'
    Assert-AuthoredFilesUnchanged $nonGitRoot $nonGitBaseline
    Check (-not (Test-Path -LiteralPath (Join-Path $nonGitRoot 'Assets/Editor/AgentContext'))) 'Saved inspection must not install exporter files'
    Check (-not (Test-Path -LiteralPath (Join-Path $nonGitRoot 'Library/AgentContext'))) 'Saved inspection must not create exporter runtime state'

    # Set up a separate Git fixture. All queries still run with Unity CLI hidden from PATH.
    [void](Invoke-Git $gitRoot @('init', '-q', '-b', 'main'))
    [void](Invoke-Git $gitRoot @('config', 'user.name', 'Dependency Free Test'))
    [void](Invoke-Git $gitRoot @('config', 'user.email', 'dependency-free@example.invalid'))
    [void](Invoke-Git $gitRoot @('add', 'Assets/Main.unity', 'Assets/Identity.prefab', 'Packages/manifest.json', 'Packages/packages-lock.json', 'ProjectSettings/ProjectVersion.txt'))
    [void](Invoke-Git $gitRoot @('commit', '-q', '-m', 'base'))
    $baseRef = (Invoke-Git $gitRoot @('rev-parse', 'HEAD') | Out-String).Trim()

    Write-Utf8 (Join-Path $gitRoot 'Assets/Main.unity') (New-UnityAsset 2)
    [void](Invoke-Git $gitRoot @('add', 'Assets/Main.unity'))
    $preIndex = Get-GitState $gitRoot
    $preAuthored = Get-AuthoredHashes $gitRoot
    $indexDiff = Invoke-ContextHelper $gitRoot 'invoke-unity-vcs-diff.ps1' @{ AssetPath = 'Assets/Main.unity'; Source = 'Index' } -WithGit
    Check ($indexDiff.success -and $indexDiff.provider -eq 'offline-exact' -and $indexDiff.candidate.kind -eq 'index') 'Staged diff should run from exact Git snapshots without CLI'
    Check ($indexDiff.totalChanges -eq 1 -and $indexDiff.counts.modified -eq 1) 'Staged diff should report the focused serialized edit'
    Assert-GitStateUnchanged $gitRoot $preIndex
    Assert-AuthoredFilesUnchanged $gitRoot $preAuthored

    Write-Utf8 (Join-Path $gitRoot 'Assets/Main.unity') (New-UnityAsset 3)
    [void](Invoke-Git $gitRoot @('add', 'Assets/Main.unity'))
    $preIndex = Get-GitState $gitRoot
    $preAuthored = Get-AuthoredHashes $gitRoot
    $summary = Invoke-ContextHelper $gitRoot 'invoke-unity-change-summary.ps1' @{ Source = 'Index' } -WithGit
    Check ($summary.success -and $summary.source -eq 'index' -and $summary.totalFiles -eq 1) 'Staged summary should run offline and stay scoped to the Unity project'
    Check ($summary.files[0].path -eq 'Assets/Main.unity' -and $summary.files[0].propertyChanges -eq 1) 'Summary should aggregate semantic changes without returning raw YAML'
    Check (@($summary.files | Where-Object { $_.path -like 'Packages/*' }).Count -eq 0) 'Package files must not appear unless changed'
    Assert-GitStateUnchanged $gitRoot $preIndex
    Assert-AuthoredFilesUnchanged $gitRoot $preAuthored

    [void](Invoke-Git $gitRoot @('commit', '-q', '-m', 'candidate'))
    $candidateRef = (Invoke-Git $gitRoot @('rev-parse', 'HEAD') | Out-String).Trim()
    $preIndex = Get-GitState $gitRoot
    $preAuthored = Get-AuthoredHashes $gitRoot
    $history = Invoke-ContextHelper $gitRoot 'invoke-unity-vcs-diff.ps1' @{ AssetPath = 'Assets/Main.unity'; Source = 'Revision'; FromRef = $baseRef; ToRef = $candidateRef } -WithGit
    Check ($history.success -and $history.baseline.revision -eq $baseRef -and $history.candidate.revision -eq $candidateRef) 'Historical diff should report resolved commit provenance'
    Check ($history.totalChanges -eq 1 -and $history.groups[0].properties[0].property -eq 'count') 'Historical diff should return the exact semantic field change'
    Assert-GitStateUnchanged $gitRoot $preIndex
    Assert-AuthoredFilesUnchanged $gitRoot $preAuthored

    Write-Utf8 (Join-Path $gitRoot 'Assets/Identity.prefab') (New-IdentityAsset '11' 0)
    $preIndex = Get-GitState $gitRoot
    $preAuthored = Get-AuthoredHashes $gitRoot
    $churn = Invoke-ContextHelper $gitRoot 'invoke-unity-vcs-diff.ps1' @{ AssetPath = 'Assets/Identity.prefab' } -WithGit
    Check ($churn.success -and $churn.provider -eq 'offline-exact') 'Identity churn comparison must remain available without CLI'
    Check ($churn.counts.added -eq 1 -and $churn.counts.removed -eq 1 -and $churn.warnings -match 'identity churn') 'Offline identity churn should remain conservative additions/removals'
    Assert-GitStateUnchanged $gitRoot $preIndex
    Assert-AuthoredFilesUnchanged $gitRoot $preAuthored
    Write-Utf8 (Join-Path $gitRoot 'Assets/Identity.prefab') (New-IdentityAsset '10' 1)

    [void](Invoke-Git $gitRoot @('branch', 'theirs', $baseRef))
    [void](Invoke-Git $gitRoot @('switch', '-q', 'theirs'))
    Write-Utf8 (Join-Path $gitRoot 'Assets/Main.unity') (New-UnityAsset 7)
    [void](Invoke-Git $gitRoot @('add', 'Assets/Main.unity'))
    [void](Invoke-Git $gitRoot @('commit', '-q', '-m', 'theirs'))
    [void](Invoke-Git $gitRoot @('switch', '-q', 'main'))
    Write-Utf8 (Join-Path $gitRoot 'Assets/Main.unity') (New-UnityAsset 4)
    [void](Invoke-Git $gitRoot @('add', 'Assets/Main.unity'))
    [void](Invoke-Git $gitRoot @('commit', '-q', '-m', 'ours'))
    $mergeOutput = & $gitPath -C $gitRoot merge theirs --no-edit 2>&1
    $mergeExitCode = $LASTEXITCODE
    Check ($mergeExitCode -ne 0 -and ($mergeOutput | Out-String) -match 'CONFLICT') 'Fixture setup should create one intentional merge conflict'

    $preIndex = Get-GitState $gitRoot
    $preAuthored = Get-AuthoredHashes $gitRoot
    $conflict = Invoke-ContextHelper $gitRoot 'invoke-unity-conflict-context.ps1' @{ AssetPath = 'Assets/Main.unity' } -WithGit
    Check ($conflict.success -and $conflict.coverage -eq 'complete' -and $conflict.base.exists -and $conflict.ours.exists -and $conflict.theirs.exists) 'Conflict analysis should read the three exact stage blobs offline'
    Check (@($conflict.groups | ForEach-Object { $_.properties } | Where-Object { $_.property -eq 'count' -and $_.classification -eq 'competing-values' }).Count -eq 1) 'Three-way conflict should identify the competing count values'
    Assert-GitStateUnchanged $gitRoot $preIndex
    Assert-AuthoredFilesUnchanged $gitRoot $preAuthored

    Check (-not (Test-Path -LiteralPath (Join-Path $gitRoot 'Assets/Editor/AgentContext'))) 'Git saved workflows must not install exporter files'
    Check (-not (Test-Path -LiteralPath (Join-Path $gitRoot 'Library/AgentContext'))) 'Git saved workflows must not create exporter runtime state'
    Write-Output "Dependency-free Unity Scene Context tests passed ($assertions assertions). CLI was hidden in every child; Git was hidden for the standalone Worktree case."
}
finally {
    foreach ($name in @('USC_TEST_PROJECT', 'USC_TEST_HELPER', 'USC_TEST_OPTIONS', 'USC_TEST_SKILL', 'USC_TEST_EXPECT_GIT', 'USC_TEST_CONTROL')) {
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    }
    $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
    $resolvedTempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($resolvedTestRoot.StartsWith($resolvedTempRoot, (Get-AgentPathComparison)) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
