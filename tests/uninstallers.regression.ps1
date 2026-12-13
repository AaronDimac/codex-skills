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
    Add-Content -LiteralPath $ExcludePath -Value @('# agent-skills-managed', $ExcludeEntry)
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
    $carriageExclude=Join-Path $testRoot 'carriage-return-exclude'
    [IO.File]::WriteAllText($carriageExclude, "/user-rule`r")
    Add-AgentGitExclusion $carriageExclude '/managed/'
    Assert-True ([IO.File]::ReadAllText($carriageExclude).StartsWith("/user-rule`r`n# agent-skills-managed`n")) 'A trailing carriage return is completed before appending a marker'
    foreach ($forceRemoval in @($false, $true)) {
        $workspace = Join-Path $testRoot "combined-$forceRemoval"
        New-Item -ItemType Directory -Force -Path $workspace | Out-Null
        & git -C $workspace init -q
        if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the disposable Git fixture.' }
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
        $projectRecord=Get-Content -Raw -LiteralPath $records[1].MetadataPath | ConvertFrom-Json -AsHashtable
        $projectRecord.addedExcludeEntries=@($projectRecord.addedExcludeEntries)+@('/Library/AgentContext/')
        $projectRecord | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $records[1].MetadataPath
        Add-Content -LiteralPath $exclude -Value @('# agent-skills-managed','/Library/AgentContext/')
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
        $remaining=@(Get-Content -LiteralPath $exclude)
        Assert-True ('/keep-local/' -cin $remaining) 'User exclusions are preserved'
        Assert-True ('/.agents/skills/fixture-skill/' -cin $remaining -and '/Assets/Editor/AgentContext/' -cin $remaining) 'Exclusions protect preserved skill and project files'
        & git -C $workspace check-ignore -q '.agents/skills/fixture-skill/unknown.txt'
        Assert-True ($LASTEXITCODE -eq 0) 'Preserved unknown skill files remain ignored by Git'
        & git -C $workspace check-ignore -q 'Library/AgentContext/snapshot.json'
        Assert-True ($LASTEXITCODE -eq 0) 'Preserved generated context remains ignored by Git'
        Assert-True (Test-Path -LiteralPath (Join-Path $contextRoot 'snapshot.json')) 'Project setup removal preserves generated context by default'
    }

    $allWorkspace = Join-Path $testRoot 'all-providers'
    New-Item -ItemType Directory -Force -Path $allWorkspace | Out-Null
    & git -C $allWorkspace init -q
    if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the disposable Git fixture.' }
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
    $remaining=@(Get-Content -LiteralPath $allExclude)
    Assert-True ('/keep-local/' -cin $remaining -and '/.agents/skills/fixture-skill/' -cin $remaining -and '/.claude/skills/fixture-skill/' -cin $remaining) 'All-provider removal preserves exclusions protecting unknown files'

    $before = Get-FixtureSnapshot $allWorkspace
    $warnings = @()
    & $uninstaller @allArguments -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
    Assert-True ($warnings.Count -eq 2 -and @($warnings | Where-Object { $_ -notmatch 'No installation metadata found' }).Count -eq 0) 'Missing metadata warns for both installations'
    Assert-True ((Get-FixtureSnapshot $allWorkspace) -ceq $before) 'Missing metadata preserves unmanaged files and exclusions'

    $worktree=Join-Path $testRoot 'separate-worktree'
    $gitDir=Join-Path $testRoot 'separate-git-directory'
    New-Item -ItemType Directory -Force -Path $worktree | Out-Null
    & git -C $worktree init -q --separate-git-dir $gitDir
    if($LASTEXITCODE -ne 0){throw 'Could not initialize the separate Git directory fixture.'}
    $nested=Join-Path $worktree 'nested'
    $separateSkill=Join-Path $nested '.agents/skills/fixture-skill'
    $separateExclude=Join-Path $gitDir 'info/exclude'
    New-RecordedFiles $separateSkill (Join-Path $separateSkill '.agent-skill-installation.json') $separateExclude '/nested/.agents/skills/fixture-skill/' | Out-Null
    Remove-Item -LiteralPath (Join-Path $separateSkill 'customized.txt'),(Join-Path $separateSkill 'unknown.txt') -Force
    & $uninstaller -Name fixture-skill -Provider Agents -Scope Workspace -RepoRoot $nested -Confirm:$false -WarningAction SilentlyContinue | Out-Null
    Assert-True (-not ((Get-Content -Raw -LiteralPath $separateExclude).Contains('/nested/.agents/skills/fixture-skill/'))) 'Valid separate Git directory and nested workspace exclusions are removed'

    $integration=Join-Path $testRoot 'installer-ownership'
    $project=Join-Path $integration 'Unity'
    foreach($path in @($integration,(Join-Path $project 'Assets'),(Join-Path $project 'Packages'),(Join-Path $project 'ProjectSettings'))){New-Item -ItemType Directory -Force -Path $path | Out-Null}
    & git -C $integration init -q
    if($LASTEXITCODE -ne 0){throw 'Could not initialize the disposable Git fixture.'}
    $integrationExclude=Join-Path $integration '.git/info/exclude'
    $userExcludeBytes=[byte[]](@(35,32,255,13,10)+@([Text.Encoding]::UTF8.GetBytes('/Unity/Assets/Editor.meta')))
    [IO.File]::WriteAllBytes($integrationExclude,$userExcludeBytes)
    $skillInstaller=Join-Path $PSScriptRoot '../scripts/install-agent-skill.ps1'
    $projectInstaller=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/install-project.ps1'

    $alias=Join-Path $testRoot 'workspace-alias'
    $aliasCreated=$false
    try { New-Item -ItemType SymbolicLink -Path $alias -Target $integration -ErrorAction Stop | Out-Null; $aliasCreated=$true }
    catch { Write-Warning "Skipping workspace alias fixture: $($_.Exception.Message)" }
    if($aliasCreated){try {
        & $skillInstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $alias -Confirm:$false | Out-Null
        Assert-True (Test-Path -LiteralPath (Join-Path $integration '.agents/skills/documentation/SKILL.md')) 'Installer accepts a linked workspace root'
        & $uninstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $alias -Confirm:$false -WarningAction SilentlyContinue | Out-Null
        Assert-True (-not(Test-Path -LiteralPath (Join-Path $integration '.agents/skills/documentation/SKILL.md'))) 'Uninstaller accepts a linked workspace root'
    }finally{Remove-Item -LiteralPath $alias -Force}}

    & $skillInstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $integration -Confirm:$false | Out-Null
    & $projectInstaller -UnityProjectRoot $project -WaitForReadySeconds 1 -Confirm:$false -WarningAction SilentlyContinue | Out-Null
    $installedExcludes=@(Get-Content -LiteralPath $integrationExclude)
    Assert-True (@($installedExcludes | Where-Object {$_ -ceq '# agent-skills-managed'}).Count -eq 4) 'Both installers mark their newly added exclusions'
    & $skillInstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $integration -Confirm:$false | Out-Null
    & $projectInstaller -UnityProjectRoot $project -WaitForReadySeconds 1 -Confirm:$false -WarningAction SilentlyContinue | Out-Null
    Assert-True ((@(Get-Content -LiteralPath $integrationExclude) -join "`n") -ceq ($installedExcludes -join "`n")) 'Repeated installation does not duplicate markers or exclusions'
    & $uninstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $integration -RemoveProjectSetup -UnityProjectRoot $project -Confirm:$false -WarningAction SilentlyContinue | Out-Null
    $remainingExcludes=@(Get-Content -LiteralPath $integrationExclude)
    Assert-True ('/Unity/Assets/Editor.meta' -cin $remainingExcludes) 'Pre-existing user exclusion survives real installation and removal'
    Assert-True (@($remainingExcludes | Where-Object {$_ -ceq '# agent-skills-managed'}).Count -eq 0) 'Both installers remove only their marked exclusions'
    $expectedExcludeBytes=[byte[]](@($userExcludeBytes)+@(10))
    Assert-True ([Convert]::ToBase64String([IO.File]::ReadAllBytes($integrationExclude)) -ceq [Convert]::ToBase64String($expectedExcludeBytes)) 'Unrelated exclusion bytes and line endings survive marker cleanup'

    $moveSource=Join-Path $testRoot 'before-rename'
    $moveDestination=Join-Path $testRoot 'after-rename'
    [void](Assert-AgentPathWithinRoot -Root $testRoot -Path $moveSource)
    [void](Assert-AgentPathWithinRoot -Root $testRoot -Path $moveDestination)
    $moveProject=Join-Path $moveSource 'Unity'
    foreach($path in @($moveSource,(Join-Path $moveProject 'Assets'),(Join-Path $moveProject 'Packages'),(Join-Path $moveProject 'ProjectSettings'))){New-Item -ItemType Directory -Force -Path $path | Out-Null}
    & git -C $moveSource init -q
    if($LASTEXITCODE -ne 0){throw 'Could not initialize the disposable Git fixture.'}
    & $skillInstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $moveSource -Confirm:$false | Out-Null
    & $projectInstaller -UnityProjectRoot $moveProject -WaitForReadySeconds 1 -Confirm:$false -WarningAction SilentlyContinue | Out-Null
    $copyDestination=Join-Path $testRoot 'copied-workspace'
    Copy-Item -LiteralPath $moveSource -Destination $copyDestination -Recurse -Force
    $originalBefore=Get-FixtureSnapshot $moveSource
    $copyExclude=Join-Path $copyDestination '.git/info/exclude'
    $copyExcludeBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($copyExclude))
    $copyArguments=@{Name='documentation';Provider='Agents';Scope='Workspace';RepoRoot=$copyDestination;RemoveProjectSetup=$true;UnityProjectRoot=(Join-Path $copyDestination 'Unity');Confirm=$false}
    $before=Get-FixtureSnapshot $copyDestination
    & $uninstaller @copyArguments -WhatIf -WarningAction SilentlyContinue | Out-Null
    Assert-True ((Get-FixtureSnapshot $copyDestination) -ceq $before) 'Copied workspace removal preview makes no changes'
    $warnings=@()
    & $uninstaller @copyArguments -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $copyDestination '.agents/skills/documentation/SKILL.md'))) 'Copied workspace skill can be uninstalled while the original exists'
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $copyDestination 'Unity/Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs'))) 'Copied workspace project setup can be uninstalled while the original exists'
    Assert-True (@($warnings | Where-Object {$_ -match 'preserving current Git exclusions'}).Count -eq 2) 'Both copied exclusion records warn for manual review'
    Assert-True ([Convert]::ToBase64String([IO.File]::ReadAllBytes($copyExclude)) -ceq $copyExcludeBefore) 'Copied workspace exclusions remain unchanged'
    Assert-True ((Get-FixtureSnapshot $moveSource) -ceq $originalBefore) 'Copied workspace removal leaves the original workspace unchanged'
    Move-Item -LiteralPath $moveSource -Destination $moveDestination
    $warnings=@()
    & $uninstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $moveDestination -RemoveProjectSetup -UnityProjectRoot (Join-Path $moveDestination 'Unity') -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $moveDestination '.agents/skills/documentation/SKILL.md'))) 'Renamed workspace skill can be uninstalled'
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $moveDestination 'Unity/Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs'))) 'Renamed workspace project setup can be uninstalled'
    Assert-True (@($warnings | Where-Object {$_ -match 'preserving current Git exclusions'}).Count -eq 2) 'Both stale exclusion records warn for manual review'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $moveDestination '.git/info/exclude')).Contains('/.agents/skills/documentation/')) 'Renamed workspace exclusions remain untouched'

    $cleanup=Join-Path $testRoot 'generated-cleanup'
    $cleanupProject=Join-Path $cleanup 'Unity'
    $cleanupContext=Join-Path $cleanupProject 'Library/AgentContext'
    New-Item -ItemType Directory -Force -Path $cleanupContext | Out-Null
    & git -C $cleanup init -q
    if($LASTEXITCODE -ne 0){throw 'Could not initialize the disposable Git fixture.'}
    $cleanupExclude=Join-Path $cleanup '.git/info/exclude'
    $cleanupEntry='/Unity/Library/AgentContext/'
    Add-AgentGitExclusion $cleanupExclude $cleanupEntry
    Set-Content -LiteralPath (Join-Path $cleanupContext 'snapshot.json') -Value 'private generated context'
    @{managedFiles=@();excludePath=$cleanupExclude;addedExcludeEntries=@($cleanupEntry)} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $cleanupContext '.agent-project-installation.json')
    $cleanupArguments=@{Name='documentation';Provider='Agents';Scope='Workspace';RepoRoot=$cleanup;RemoveProjectSetup=$true;RemoveGeneratedContext=$true;UnityProjectRoot=$cleanupProject;Confirm=$false}
    $before=Get-FixtureSnapshot $cleanup
    & $uninstaller @cleanupArguments -WhatIf -WarningAction SilentlyContinue | Out-Null
    Assert-True ((Get-FixtureSnapshot $cleanup) -ceq $before) 'Generated context cleanup preview makes no changes'
    & $uninstaller @cleanupArguments -WarningAction SilentlyContinue | Out-Null
    Assert-True (-not(Test-Path -LiteralPath $cleanupContext)) 'Explicit generated context removal deletes the context'
    Assert-True (-not((Get-Content -Raw -LiteralPath $cleanupExclude).Contains($cleanupEntry))) 'Generated context exclusion is removed only after its contents are removed'

    $linked=Join-Path $testRoot 'linked-exclude'
    $linkedProject=Join-Path $linked 'Unity'
    foreach($path in @($linked,(Join-Path $linkedProject 'Assets'),(Join-Path $linkedProject 'Packages'),(Join-Path $linkedProject 'ProjectSettings'))){New-Item -ItemType Directory -Force -Path $path | Out-Null}
    & git -C $linked init -q
    if($LASTEXITCODE -ne 0){throw 'Could not initialize the disposable Git fixture.'}
    $info=Join-Path $linked '.git/info'
    $outside=Join-Path $testRoot 'linked-exclude-target'
    New-Item -ItemType Directory -Force -Path $outside | Out-Null
    Set-Content -LiteralPath (Join-Path $outside 'exclude') -Value 'do not modify'
    Remove-Item -LiteralPath (Join-Path $info 'exclude') -Force
    Remove-Item -LiteralPath $info -Force
    $linkType='SymbolicLink'
    $linkCreated=$false
    try { New-Item -ItemType $linkType -Path $info -Target $outside -ErrorAction Stop | Out-Null; $linkCreated=$true }
    catch { Write-Warning "Skipping linked-exclusion fixture: $($_.Exception.Message)" }
    if($linkCreated){try {
        foreach($kind in @('skill','project')){
            $rejected=$false
            try {
                if($kind -eq 'skill'){& $skillInstaller -Name documentation -Provider Agents -Scope Workspace -RepoRoot $linked -Confirm:$false | Out-Null}
                else{& $projectInstaller -UnityProjectRoot $linkedProject -WaitForReadySeconds 1 -Confirm:$false | Out-Null}
            }catch{$rejected=$true}
            Assert-True $rejected "The $kind installer rejects linked Git exclusion paths"
            Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $outside 'exclude')).Trim() -ceq 'do not modify') "The $kind installer leaves the linked target unchanged"
        }
        Assert-True (-not(Test-Path -LiteralPath (Join-Path $linked '.agents/skills/documentation'))) 'Linked exclusion is rejected before skill files are installed'
        Assert-True (-not(Test-Path -LiteralPath (Join-Path $linkedProject 'Assets/Editor/AgentContext'))) 'Linked exclusion is rejected before project files are installed'
    }finally{Remove-Item -LiteralPath $info -Force}}

    foreach($kind in @('skill','project')){
        $workspace=Join-Path $testRoot "unmarked-$kind"
        New-Item -ItemType Directory -Force -Path $workspace | Out-Null
        & git -C $workspace init -q
        if($LASTEXITCODE -ne 0){throw 'Could not initialize the disposable Git fixture.'}
        $skill=Join-Path $workspace '.agents/skills/fixture-skill'
        $context=Join-Path $workspace 'Library/AgentContext'
        New-Item -ItemType Directory -Force -Path $skill,$context | Out-Null
        $exclude=Join-Path $workspace '.git/info/exclude'
        $entry=if($kind -eq 'project'){'/Assets/Editor/AgentContext/'}else{'/.agents/skills/fixture-skill/'}
        Set-Content -LiteralPath $exclude -Value '# user-owned exclusion', $entry
        $metadataPath=if($kind -eq 'project'){Join-Path $context '.agent-project-installation.json'}else{Join-Path $skill '.agent-skill-installation.json'}
        @{managedFiles=@();excludePath=$exclude;addedExcludeEntries=@($entry)} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $metadataPath
        $arguments=@{Name='fixture-skill';Provider='Agents';Scope='Workspace';RepoRoot=$workspace;Confirm=$false}
        if($kind -eq 'project'){$arguments.RemoveProjectSetup=$true;$arguments.UnityProjectRoot=$workspace}
        $warnings=@()
        & $uninstaller @arguments -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        Assert-True ((Get-Content -Raw -LiteralPath $exclude).Contains($entry)) "Unmarked $kind exclusion is preserved despite a forged ownership record"
        Assert-True (@($warnings | Where-Object {$_ -match 'Preserving unmarked Git exclusion'}).Count -eq 1) "Unmarked $kind exclusion requires manual review"
    }

    foreach ($kind in @('skill','project','entry')) {
        $workspace = Join-Path $testRoot "hostile-$kind"
        New-Item -ItemType Directory -Force -Path $workspace | Out-Null
        & git -C $workspace init -q
        if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the disposable Git fixture.' }
        $skill = Join-Path $workspace '.agents/skills/fixture-skill'
        $context = Join-Path $workspace 'Library/AgentContext'
        New-Item -ItemType Directory -Force -Path $skill,$context | Out-Null
        $victim = Join-Path $testRoot "victim-$kind.txt"
        Set-Content -LiteralPath $victim -Value 'keep', 'remove-me'
        $exclude = Join-Path $workspace '.git/info/exclude'
        Add-Content -LiteralPath $exclude -Value 'remove-me'
        $record = @{managedFiles=@();excludePath=$(if($kind -eq 'entry'){$exclude}else{$victim});addedExcludeEntries=@('remove-me')}
        $metadataPath = if($kind -eq 'project'){Join-Path $context '.agent-project-installation.json'}else{Join-Path $skill '.agent-skill-installation.json'}
        $record | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $metadataPath
        $arguments = @{Name='fixture-skill';Provider='Agents';Scope='Workspace';RepoRoot=$workspace;Confirm=$false}
        if($kind -eq 'project'){$arguments.RemoveProjectSetup=$true;$arguments.UnityProjectRoot=$workspace}
        $rejected=$false
        try { & $uninstaller @arguments -WarningAction SilentlyContinue | Out-Null } catch { $rejected=$true }
        Assert-True $rejected "Hostile $kind metadata is rejected"
        Assert-True ((Get-Content -Raw -LiteralPath $victim).Contains('remove-me')) "Hostile $kind metadata cannot alter an external file"
        Assert-True ((Get-Content -Raw -LiteralPath $exclude).Contains('remove-me')) "Hostile $kind metadata cannot remove unrelated exclusions"
        Assert-True (Test-Path -LiteralPath $metadataPath) "Hostile $kind metadata is preserved for inspection"
    }

    Write-Host "Uninstaller regression suite passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($resolvedTestRoot.StartsWith($resolvedTemp, (Get-AgentPathComparison)) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
