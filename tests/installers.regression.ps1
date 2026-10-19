#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()

Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$portableInstaller = Join-Path $repositoryRoot 'scripts/install-agent-skill.ps1'
$compatibilityInstaller = Join-Path $repositoryRoot 'plugins/unity-scene-context/scripts/install-project.ps1'
$sourceSkill = Join-Path $repositoryRoot 'plugins/unity-scene-context/skills/unity-scene-context'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("unity-scene-context-tests-{0}" -f [Guid]::NewGuid().ToString('N'))
$script:assertions = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    $script:assertions++
    if ($Expected -ne $Actual) {
        throw "Assertion failed: $Message`nExpected: $Expected`nActual:   $Actual"
    }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)
    $script:assertions++
    try {
        & $Action
    }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) {
            throw "Assertion failed: $Message`nUnexpected error: $($_.Exception.Message)"
        }
        return
    }
    throw "Assertion failed: $Message`nExpected an exception matching: $Pattern"
}

function Invoke-Git {
    param([string]$WorkingDirectory, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & git -C $WorkingDirectory @Arguments 2>&1
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed in $WorkingDirectory`n$($output -join [Environment]::NewLine)"
    }
    return $output
}

function New-UnityProject {
    param([string]$Path, [switch]$PreExistingEditor)
    New-Item -ItemType Directory -Force -Path (Join-Path $Path 'Assets'), (Join-Path $Path 'Packages'), (Join-Path $Path 'ProjectSettings') | Out-Null
    if ($PreExistingEditor) {
        New-Item -ItemType Directory -Force -Path (Join-Path $Path 'Assets/Editor') | Out-Null
    }
}

function Assert-SkillCopy {
    param([string]$Destination)
    $installedNames=@(Get-ChildItem -LiteralPath $Destination -Recurse -Force | Select-Object -ExpandProperty Name)
    Assert-True ('unity-cli-release-review' -notin $installedNames -and 'baseline.json' -notin $installedNames -and 'unity-cli-benchmark.py' -notin $installedNames -and 'tests' -notin $installedNames) 'Development review and benchmark tooling must be excluded from installed skill payloads'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path (Split-Path $Destination) 'unity-cli-release-review'))) 'Development skill must not be installed as a sibling skill'
    foreach ($sourceFile in Get-ChildItem -LiteralPath $sourceSkill -File -Recurse) {
        $relative = $sourceFile.FullName.Substring($sourceSkill.Length).TrimStart('\', '/')
        $copy = Join-Path $Destination $relative
        Assert-True (Test-Path -LiteralPath $copy -PathType Leaf) "Installed copy is missing $relative"
        Assert-Equal (Get-FileHash -LiteralPath $sourceFile.FullName -Algorithm SHA256).Hash (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash "$relative must be byte-identical"
    }
    foreach ($required in @(
        'SKILL.md',
        'references\request-contract.md',
        'references\unity-cli-dependency.json',
        'scripts/install-project.ps1',
        'scripts/invoke-unity-vcs-diff.ps1',
        'assets\unity\Editor\AgentContext\AgentSceneSnapshotExporter.cs',
        'assets\unity\Editor\AgentContext\AgentSceneSnapshotExporter.Discovery.cs',
        'assets\unity\Editor\AgentContext\AgentSceneSnapshotExporter.Artifacts.cs',
        'assets\unity\Editor\AgentContext\AgentContextProjectionProvider.cs',
        '.agent-skill-installation.json'
    )) {
        Assert-True (Test-Path -LiteralPath (Join-Path $Destination $required) -PathType Leaf) "Installed package must contain $required"
    }
}

function Assert-Ignored {
    param([string]$Repository, [string]$Path, [bool]$Expected)
    $output = & git -C $Repository check-ignore -v -- $Path 2>&1
    $ignored = $LASTEXITCODE -eq 0
    Assert-Equal $Expected $ignored "Ignore state for $Path"
    if ($Expected) {
        Assert-True (($output | Out-String) -match 'info[/\\]exclude') "$Path must be ignored by the local exclude file"
    }
}

New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $skillInstructions = Get-Content -Raw -LiteralPath (Join-Path $sourceSkill 'SKILL.md')
    Assert-True ($skillInstructions.Contains('Test-Path -LiteralPath')) 'Skill preflight must require direct literal exporter checks'
    Assert-True ($skillInstructions -match '(?is)\bdo\s+not\s+use\b.*?\brg\b.*?\brg\s+--files\b.*?\bGit\s+status\b') 'Skill preflight must warn that Git-aware discovery hides excluded exporters'

    $workspaceMappings = [ordered]@{
        Codex = '.agents/skills'
        Claude = '.claude/skills'
        Gemini = '.gemini/skills'
        Copilot = '.github/skills'
        Cursor = '.cursor/skills'
        OpenCode = '.opencode/skills'
        Agents = '.agents/skills'
    }
    $userMappings = [ordered]@{
        Codex = '.agents/skills'
        Claude = '.claude/skills'
        Gemini = '.gemini/skills'
        Copilot = '.copilot\skills'
        Cursor = '.cursor/skills'
        OpenCode = '.config/opencode/skills'
        Agents = '.agents/skills'
    }

    foreach ($provider in $workspaceMappings.Keys) {
        $workspace = Join-Path $testRoot "workspace-$provider"
        New-Item -ItemType Directory -Path $workspace | Out-Null
        & $portableInstaller -Name unity-scene-context -Provider $provider -Scope Workspace -RepoRoot $workspace | Out-Null
        $destination = Join-Path (Join-Path $workspace $workspaceMappings[$provider]) 'unity-scene-context'
        Assert-SkillCopy $destination
        & $portableInstaller -Name unity-scene-context -Provider $provider -Scope Workspace -RepoRoot $workspace | Out-Null
        Assert-SkillCopy $destination
    }

    $profile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    foreach ($provider in $userMappings.Keys) {
        $expected = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $profile $userMappings[$provider]) 'unity-scene-context'))
        $preview = (& $portableInstaller -Name unity-scene-context -Provider $provider -Scope User -WhatIf 6>&1 | Out-String)
        Assert-True ($preview.Contains($expected)) "$provider user mapping must resolve to $expected"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $expected '.agent-skill-installation.json'))) "$provider -WhatIf must not install files"
    }
    $allUserPreview = (& $portableInstaller -Name unity-scene-context -Provider All -Scope User -WhatIf 6>&1 | Out-String)
    Assert-True ($allUserPreview.Contains((Join-Path $profile '.agents/skills/unity-scene-context'))) 'All user scope must include the Agents copy'
    Assert-True ($allUserPreview.Contains((Join-Path $profile '.claude/skills/unity-scene-context'))) 'All user scope must include the Claude copy'

    $allWorkspace = Join-Path $testRoot 'workspace-all'
    New-Item -ItemType Directory -Path $allWorkspace | Out-Null
    & $portableInstaller -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $allWorkspace | Out-Null
    $allCopies = @(Get-ChildItem -LiteralPath $allWorkspace -Filter '.agent-skill-installation.json' -File -Recurse -Force)
    Assert-Equal 2 $allCopies.Count 'All must create exactly two deduplicated copies'
    $agentsCopy = Join-Path $allWorkspace '.agents/skills/unity-scene-context'
    $claudeCopy = Join-Path $allWorkspace '.claude/skills/unity-scene-context'
    Assert-SkillCopy $agentsCopy
    Assert-SkillCopy $claudeCopy

    # Core project setup must work with Unity CLI available on PATH while
    # leaving optional packages and the project manifest untouched.
    $optOutProject = Join-Path $testRoot 'unity-opt-out-install'
    New-UnityProject $optOutProject
    $optOutManifest = Join-Path $optOutProject 'Packages/manifest.json'
    Set-Content -LiteralPath $optOutManifest -Value '{"dependencies":{}}' -Encoding UTF8
    $optOutManifestHash = (Get-FileHash -LiteralPath $optOutManifest -Algorithm SHA256).Hash
    $cliSpyDirectory = Join-Path $testRoot 'installer-cli-spy-path'
    New-Item -ItemType Directory -Path $cliSpyDirectory | Out-Null
    $cliSpyLog = Join-Path $testRoot 'installer-cli-spy.log'
    $cliSpySource = @'
using System;
using System.IO;
public class InstallerCliSpy {
 public static int Main(string[] args) {
  File.AppendAllText(Environment.GetEnvironmentVariable("INSTALLER_CLI_SPY_LOG"), String.Join(" ", args) + Environment.NewLine);
  Console.Write("1.0.0-beta.13");
  return 0;
 }
}
'@
    New-FixtureExecutable -Source $cliSpySource -OutputPath (Join-Path $cliSpyDirectory $(if ($IsWindows) { 'unity.exe' } else { 'unity' }))
    $optOutChildScript = Join-Path $testRoot 'opt-out-install-child.ps1'
    @'
    param([string]$Installer, [string]$Project, [string]$ExpectedCli)
$ErrorActionPreference = 'Stop'
$foundCli = Get-Command $(if ($IsWindows) { 'unity.exe' } else { 'unity' }) -CommandType Application -ErrorAction Stop | Select-Object -First 1
if ([IO.Path]::GetFullPath($foundCli.Source) -ine [IO.Path]::GetFullPath($ExpectedCli)) { throw 'The child PATH did not resolve the expected Unity CLI spy.' }
& $Installer -UnityProjectRoot $Project -WaitForReadySeconds 1
if ($LASTEXITCODE) { exit $LASTEXITCODE }
'@ | Set-Content -LiteralPath $optOutChildScript -Encoding UTF8
    $optOutStart = [Diagnostics.ProcessStartInfo]::new((Get-AgentPowerShellPath))
    $optOutStart.UseShellExecute = $false
    $optOutStart.ArgumentList.Add('-NoProfile')
    $optOutStart.ArgumentList.Add('-ExecutionPolicy')
    $optOutStart.ArgumentList.Add('Bypass')
    $optOutStart.ArgumentList.Add('-File')
    $optOutStart.ArgumentList.Add($optOutChildScript)
    $optOutStart.ArgumentList.Add((Join-Path $agentsCopy 'scripts/install-project.ps1'))
    $optOutStart.ArgumentList.Add($optOutProject)
    $optOutStart.ArgumentList.Add((Join-Path $cliSpyDirectory $(if ($IsWindows) { 'unity.exe' } else { 'unity' })))
    $optOutStart.Environment['PATH'] = $cliSpyDirectory
    $optOutStart.Environment['INSTALLER_CLI_SPY_LOG'] = $cliSpyLog
    $optOutProcess = [Diagnostics.Process]::new()
    $optOutProcess.StartInfo = $optOutStart
    try {
        if (-not $optOutProcess.Start()) { throw 'Could not start the isolated opt-out installer process.' }
        if (-not $optOutProcess.WaitForExit(30000)) {
            $optOutProcess.Kill($true)
            [void]$optOutProcess.WaitForExit(1000)
            throw 'The isolated opt-out installer process timed out.'
        }
        Assert-Equal 0 $optOutProcess.ExitCode 'Core project setup must complete without optional Unity dependencies'
    }
    finally { $optOutProcess.Dispose() }
    Assert-True (Test-Path -LiteralPath (Join-Path $optOutProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs') -PathType Leaf) 'Dependency-free project setup must still install the bundled exporter'
    Assert-True (-not (Test-Path -LiteralPath $cliSpyLog)) 'Core project setup must not invoke an available Unity CLI'
    Assert-True ($null -eq ((Get-Content -Raw -LiteralPath $optOutManifest | ConvertFrom-Json).dependencies.'com.unity.pipeline')) 'Core project setup must not add Unity Pipeline'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $optOutProject 'Packages/packages-lock.json'))) 'Core project setup must not create or resolve a package lockfile'
    Assert-Equal $optOutManifestHash (Get-FileHash -LiteralPath $optOutManifest -Algorithm SHA256).Hash 'Core project setup must preserve the package manifest bytes'

    $customSkill = Join-Path $claudeCopy 'SKILL.md'
    Set-Content -LiteralPath $customSkill -Value 'local customization' -NoNewline
    Assert-Throws { & $portableInstaller -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $allWorkspace | Out-Null } 'local changes' 'A differing portable skill file must be refused'
    Assert-Equal 'local customization' (Get-Content -Raw -LiteralPath $customSkill) 'Refusal must preserve local customization'
    & $portableInstaller -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $allWorkspace -Force | Out-Null
    Assert-SkillCopy $claudeCopy

    # Run the project installer from the installed package, with no dependency on
    # the source checkout's plugin-root compatibility adapter or assets.
    $nonGitProject = Join-Path $testRoot 'unity-non-git'
    New-UnityProject $nonGitProject
    $warnings = @()
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $nonGitProject -WaitForReadySeconds 1 -WarningVariable warnings | Out-Null
    Assert-True ($warnings.Count -gt 0) 'A non-Git install must warn about missing local excludes'
    Assert-True (($warnings | Out-String) -match 'No Git worktree') 'The non-Git warning must make no ignore claim'
    $installedExporter = Join-Path $nonGitProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs'
    Assert-True (Test-Path -LiteralPath $installedExporter) 'Copied installer must install its bundled exporter'
    $installedExporterSource = Get-Content -Raw -LiteralPath $installedExporter
    Assert-True ($installedExporterSource -match '(?s)private sealed class RequestQuery\s*\{.*?public string\[\] fieldPaths;.*?\}\s*\[Serializable\]\s*private sealed class CompareTarget') 'Installed RequestQuery must declare the top-level fieldPaths contract'

    $gitProject = Join-Path $testRoot 'unity-git-existing-editor'
    New-UnityProject $gitProject -PreExistingEditor
    Invoke-Git $gitProject init | Out-Null
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $gitProject -WaitForReadySeconds 1 | Out-Null
    $installedDiscovery = Join-Path $gitProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.Discovery.cs'
    Assert-True (Test-Path -LiteralPath $installedDiscovery -PathType Leaf) 'Direct literal checks must find the installed Discovery exporter'
    $installedDiscoverySource = Get-Content -Raw -LiteralPath $installedDiscovery
    Assert-True ($installedDiscoverySource -match 'UnityEventSummary \{ public int listenerIndex;.*?targetHierarchyPath;.*?targetIndexedPath;.*?targetComponentOrdinal;') 'Compact UnityEvent summaries must preserve actionable target identity'
    Assert-True ($installedDiscoverySource.Contains('.events[') -and $installedDiscoverySource.Contains('.listeners[')) 'UnityEvent comparisons must emit listener-level difference paths'
    Assert-True (-not $installedDiscoverySource.Contains('path + ".listeners"')) 'UnityEvent comparisons must not collapse all listeners into one aggregate difference'
    $gitAwareFiles = (Invoke-Git $gitProject ls-files --cached --others --exclude-standard | Out-String)
    Assert-True (-not $gitAwareFiles.Contains('AgentSceneSnapshotExporter.Discovery.cs')) 'Git-aware discovery should reproduce the intentional Git-exclude false negative'
    New-Item -ItemType Directory -Force -Path (Join-Path $gitProject 'Library/AgentContext') | Out-Null
    Set-Content -LiteralPath (Join-Path $gitProject 'Assets/Editor/AgentContext.meta') -Value 'dummy'
    Set-Content -LiteralPath (Join-Path $gitProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs.meta') -Value 'dummy'
    Set-Content -LiteralPath (Join-Path $gitProject 'Assets/Editor.meta') -Value 'shared editor metadata'
    Set-Content -LiteralPath (Join-Path $gitProject 'Library/AgentContext/result.json') -Value '{}'
    Assert-Ignored $gitProject 'Assets/Editor/AgentContext.meta' $true
    Assert-Ignored $gitProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs.meta' $true
    Assert-Ignored $gitProject 'Library/AgentContext/result.json' $true
    Assert-Ignored $gitProject 'Assets/Editor.meta' $false
    $excludePathOutput = Invoke-Git $gitProject rev-parse --git-path info/exclude
    $excludePath = [string]$excludePathOutput
    if (-not [System.IO.Path]::IsPathRooted($excludePath)) { $excludePath = Join-Path $gitProject $excludePath }
    $before = @(Get-Content -LiteralPath $excludePath)
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $gitProject -WaitForReadySeconds 1 | Out-Null
    $after = @(Get-Content -LiteralPath $excludePath)
    Assert-Equal $before.Count $after.Count 'Project installer exclusions must be idempotent'

    $createdEditorProject = Join-Path $testRoot 'unity-git-created-editor'
    New-UnityProject $createdEditorProject
    Invoke-Git $createdEditorProject init | Out-Null
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $createdEditorProject -WaitForReadySeconds 1 | Out-Null
    Set-Content -LiteralPath (Join-Path $createdEditorProject 'Assets/Editor.meta') -Value 'generated editor metadata'
    Assert-Ignored $createdEditorProject 'Assets/Editor.meta' $true

    $conflictProject = Join-Path $testRoot 'unity-conflict'
    New-UnityProject $conflictProject -PreExistingEditor
    New-Item -ItemType Directory -Force -Path (Join-Path $conflictProject 'Assets/Editor/AgentContext') | Out-Null
    Set-Content -LiteralPath (Join-Path $conflictProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs') -Value 'local exporter'
    Assert-Throws { & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $conflictProject -WaitForReadySeconds 1 | Out-Null } 'local changes' 'A differing exporter must be refused'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $conflictProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.Discovery.cs'))) 'Conflict preflight must prevent a partial exporter copy'
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $conflictProject -Force -WaitForReadySeconds 1 -WarningAction SilentlyContinue | Out-Null
    Assert-Equal (Get-FileHash -LiteralPath (Join-Path $agentsCopy 'assets\unity\Editor\AgentContext\AgentSceneSnapshotExporter.cs') -Algorithm SHA256).Hash (Get-FileHash -LiteralPath (Join-Path $conflictProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs') -Algorithm SHA256).Hash '-Force must intentionally replace a customized exporter'

    $wrapperProject = Join-Path $testRoot 'unity-wrapper'
    New-UnityProject $wrapperProject
    & $compatibilityInstaller -UnityProjectRoot $wrapperProject -WaitForReadySeconds 1 -WarningAction SilentlyContinue | Out-Null
    Assert-True (Test-Path -LiteralPath (Join-Path $wrapperProject 'Assets/Editor/AgentContext/AgentSceneSnapshotExporter.Discovery.cs')) 'Compatibility wrapper must invoke the canonical installer'

    $mainRepository = Join-Path $testRoot 'worktree-main'
    $worktree = Join-Path $testRoot 'worktree-unity'
    New-Item -ItemType Directory -Path $mainRepository | Out-Null
    Invoke-Git $mainRepository init | Out-Null
    Invoke-Git $mainRepository config user.name 'Regression Test' | Out-Null
    Invoke-Git $mainRepository config user.email 'regression@example.invalid' | Out-Null
    Set-Content -LiteralPath (Join-Path $mainRepository 'seed.txt') -Value 'seed'
    Invoke-Git $mainRepository add seed.txt | Out-Null
    Invoke-Git $mainRepository commit -m seed | Out-Null
    Invoke-Git $mainRepository worktree add -b unity-test $worktree | Out-Null
    New-UnityProject $worktree
    & (Join-Path $agentsCopy 'scripts/install-project.ps1') -UnityProjectRoot $worktree -WaitForReadySeconds 1 | Out-Null
    $worktreeExcludeOutput = Invoke-Git $worktree rev-parse --git-path info/exclude
    $worktreeExclude = [string]$worktreeExcludeOutput
    if (-not [System.IO.Path]::IsPathRooted($worktreeExclude)) { $worktreeExclude = Join-Path $worktree $worktreeExclude }
    Assert-True (Test-Path -LiteralPath $worktreeExclude -PathType Leaf) 'Worktree-resolved exclude file must exist'
    Assert-True ((Get-Content -Raw -LiteralPath $worktreeExclude).Contains('/Assets/Editor/AgentContext/')) 'Worktree-resolved exclude file must receive exporter entry'
    Set-Content -LiteralPath (Join-Path $worktree 'Assets/Editor/AgentContext.meta') -Value 'dummy'
    Assert-Ignored $worktree 'Assets/Editor/AgentContext.meta' $true

    Write-Host "Installer regression suite passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolvedTestRoot.StartsWith($resolvedTemp, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
