#requires -Version 7.6
#requires -PSEdition Core

<#
.SYNOPSIS
Installs the portable skill and, optionally, its Unity project exporter.
.PARAMETER InstallUnityPipeline
Installs the optional Unity Pipeline package. The installer suppresses Unity CLI's companion-skill updates when --no-skill is available. Other CLI versions may install or update the unity-pipeline skill in agent clients.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')][string]$Name,
    [Parameter(Mandatory = $true)][ValidateSet('Codex','Claude','Gemini','Copilot','Cursor','OpenCode','Agents','All')][string]$Provider,
    [ValidateSet('User','Workspace')][string]$Scope = 'User',
    [string]$RepoRoot,
    [switch]$Force,
    [switch]$InstallUnityCli,
    [switch]$ReplaceUnityCli,
    [switch]$InstallUnityPipeline,
    [switch]$ReplaceUnityPipeline,
    [string]$UnityPipelineVersion,
    [string]$UnityCliPath,
    [switch]$AllowLegacyProjectRoot,
    [switch]$SetupProject,
    [string]$UnityProjectRoot,
    [string]$StartPath,
    [ValidateRange(0,12)][int]$SearchDepth = 6,
    [ValidateRange(1,600)][int]$WaitForReadySeconds = 90
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-skill-installation.psm1') -Force

function FullPath([string]$Path) { (ConvertTo-AgentFullPath $Path) }
function IsUnityRoot([string]$Path) {
    $required = @('Assets','ProjectSettings')
    if (-not $AllowLegacyProjectRoot) { $required += 'Packages' }
    foreach ($name in $required) { if (-not (Test-Path -LiteralPath (Join-Path $Path $name) -PathType Container)) { return $false } }
    return $true
}
function Get-SkillSource([string]$SkillName) {
    $repo = FullPath (Join-Path $PSScriptRoot '..')
    $matches = @(Get-ChildItem -LiteralPath (Join-Path $repo 'plugins') -Directory | ForEach-Object {
        $candidate = Join-Path $_.FullName "skills/$SkillName"
        if (Test-Path -LiteralPath (Join-Path $candidate 'SKILL.md') -PathType Leaf) { $candidate }
    })
    if ($matches.Count -eq 0) { throw "No published skill named '$SkillName' was found under plugins/*/skills/." }
    if ($matches.Count -gt 1) { throw "More than one published skill is named '$SkillName'; installation is ambiguous." }
    $source = FullPath $matches[0]; $pluginRoot = Split-Path (Split-Path $source -Parent) -Parent
    $manifestPath = Join-Path $pluginRoot '.codex-plugin/plugin.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "The skill's source plugin has no manifest: $pluginRoot" }
    $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
    [pscustomobject]@{ Source=$source; PluginName=[string]$manifest.name; PluginVersion=[string]$manifest.version; Repository=[string]$manifest.repository }
}
function Get-SkillsRoot([string]$ProviderName,[string]$InstallScope,[string]$Workspace) {
    return Get-AgentSkillsRoot -Provider $ProviderName -Scope $InstallScope -Workspace $Workspace
}
function Get-Relative([string]$Base,[string]$Path) { [IO.Path]::GetRelativePath($Base,$Path).Replace('\','/') }
function Get-WorkspaceExclude([string]$Workspace) {
    if ($Scope -ne 'Workspace') { return $null }
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        Write-Warning 'Git is not installed. Workspace skill files will be installed without local ignore entries.'
        return $null
    }
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $top = (& git -C $Workspace rev-parse --show-toplevel 2>$null); $topExitCode = $LASTEXITCODE }
    finally { $ErrorActionPreference = $previousErrorActionPreference }
    if ($topExitCode -ne 0 -or -not $top) {
        Write-Warning 'No Git worktree was detected. Workspace skill files will be installed without local ignore entries.'
        return $null
    }
    $gitRoot = FullPath ([string]$top.Trim())
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $resolved = ([string](& git -C $Workspace rev-parse --git-path info/exclude 2>$null)).Trim(); $resolvedExitCode = $LASTEXITCODE }
    finally { $ErrorActionPreference = $previousErrorActionPreference }
    if ($resolvedExitCode -ne 0 -or -not $resolved) { throw 'Git detected a worktree but could not resolve its local exclude file.' }
    $excludePath = if ([IO.Path]::IsPathRooted($resolved)) { FullPath $resolved } else { FullPath (Join-Path $Workspace $resolved) }
    [pscustomobject]@{ GitRoot=$gitRoot; ExcludePath=$excludePath }
}
function Get-SourceFiles([string]$Root) { @(Get-ChildItem -LiteralPath $Root -File -Recurse | Sort-Object FullName) }
function Read-Json([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }
function Get-UnityCliState($Package) {
    $contractPath = Join-Path $Package.Source 'references/unity-cli-dependency.json'
    if (-not (Test-Path -LiteralPath $contractPath -PathType Leaf)) { return $null }
    Import-Module (Join-Path $Package.Source 'scripts/unity-setup.psm1') -Force -DisableNameChecking
    $state = Get-SceneSetupCli -UnityCliPath $UnityCliPath
    [pscustomobject]@{Contract=(Read-Json $contractPath);Path=$state.path;DetectedVersion=$state.version;DetectionError=if($state.state -eq 'undetectable'){$state.message}else{$null};Compatible=($state.classification -in @('tested','newerUntested') -and $state.state -ne 'undetectable');Classification=$state.classification}
}
function Install-RequiredUnityCli($State,$Package) {
    $required = [string]$State.Contract.requiredVersion
    $detected = if ($State.DetectedVersion) { [string]$State.DetectedVersion } elseif ($State.DetectionError) { "<unavailable: $($State.DetectionError)>" } else { '<not installed>' }
    $installAdvice = if ($IsWindows) { 'Use -InstallUnityCli for unavailable/unsupported versions, or -InstallUnityCli -ReplaceUnityCli for explicit replacement.' } else { 'Install Unity CLI separately and use PATH or -UnityCliPath; automatic CLI installation is Windows-only.' }
    Write-Warning "Unity Scene Context $($Package.PluginVersion) recommends Unity CLI $required as the installation target.`nThe installed Unity CLI is $detected.`nUntested newer versions are probed at runtime. $installAdvice"
    if (-not $InstallUnityCli) { return $State }
    if (-not $PSCmdlet.ShouldProcess("user-global Unity CLI ($required)", "Download the official SHA-256-verifying installer and install or replace unity.exe")) { return $State }
    Import-Module (Join-Path $Package.Source 'scripts/unity-setup.psm1') -Force -DisableNameChecking
    $script:UnityCliPath = Install-SceneSetupCli
    $newPath = $script:UnityCliPath
    $updated = Get-UnityCliState $Package
    if (-not $updated.Path -and (Test-Path -LiteralPath $newPath -PathType Leaf)) {
        $script:UnityCliPath = $newPath
        $updated = Get-UnityCliState $Package
    }
    if (-not $updated.Compatible -or $updated.DetectedVersion -ne $required) { throw "Unity CLI installation completed but exact version $required could not be verified. Open a new terminal if PATH changes are not visible, or pass -UnityCliPath explicitly." }
    Write-Host "Verified Unity CLI $required at $($updated.Path). Open a new terminal if the updated PATH is not visible in existing shells."
    return $updated
}
function Test-SkillPreflight([string]$Source,[string]$Destination,[bool]$AllowOverwrite) {
    if (Test-Path -LiteralPath $Destination -PathType Leaf) { throw "The destination is a file, not a skill directory: $Destination" }
    $metadataPath = Join-Path $Destination '.agent-skill-installation.json'
    $old = if (Test-Path -LiteralPath $metadataPath -PathType Leaf) { Read-Json $metadataPath } else { $null }
    foreach ($file in Get-SourceFiles $Source) {
        $relative = Get-Relative $Source $file.FullName; $target = Get-AgentContainedPath $Destination $relative
        if (Test-Path -LiteralPath $target -PathType Container) { throw "The destination is a directory, not a skill file: $target" }
        if ((Test-Path -LiteralPath $target -PathType Leaf) -and -not $AllowOverwrite) {
            $same = (Get-FileHash $file.FullName -Algorithm SHA256).Hash -eq (Get-FileHash $target -Algorithm SHA256).Hash
            if (-not $same) { throw "$target has local changes. Re-run with -Force only if you intend to replace them." }
        }
    }
    if ($old -and $old.managedFiles) {
        foreach ($entry in @($old.managedFiles)) {
            $target = Get-AgentContainedPath $Destination ([string]$entry.path)
            if ((Test-Path -LiteralPath $target -PathType Leaf) -and -not $AllowOverwrite) {
                $actual = (Get-FileHash $target -Algorithm SHA256).Hash
                if ([string]$entry.sha256 -ne $actual -and -not (Get-SourceFiles $Source | Where-Object { (Get-AgentPathComparer).Equals((Get-Relative $Source $_.FullName), [string]$entry.path) })) {
                    throw "$target has local changes and is obsolete. Re-run with -Force only if you intend to remove it."
                }
            }
        }
    }
}
function Install-Skill([string]$Source,[string]$Destination,$Package,$WorkspaceExclude) {
    if (-not $PSCmdlet.ShouldProcess($Destination,"Install skill '$Name'")) { return }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    $managed = @()
    foreach ($file in Get-SourceFiles $Source) {
        $relative = Get-Relative $Source $file.FullName; $target = Get-AgentContainedPath $Destination $relative
        New-Item -ItemType Directory -Path (Split-Path $target -Parent) -Force | Out-Null
        if (-not (Test-Path -LiteralPath $target) -or (Get-FileHash $file.FullName).Hash -ne (Get-FileHash $target).Hash) { Copy-Item -LiteralPath $file.FullName -Destination $target -Force }
        $managed += [pscustomobject]@{ path=$relative.Replace('\','/'); sha256=(Get-FileHash $target -Algorithm SHA256).Hash }
    }
    $old = $null
    $oldMetadataPath = Join-Path $Destination '.agent-skill-installation.json'
    if (Test-Path -LiteralPath $oldMetadataPath -PathType Leaf) {
        $old = Read-Json $oldMetadataPath
        $newPaths = [Collections.Generic.HashSet[string]]::new([string[]]@($managed | ForEach-Object { [string]$_.path }), (Get-AgentPathComparer))
        foreach ($entry in @($old.managedFiles)) {
            if ($newPaths.Contains([string]$entry.path)) { continue }
            $obsolete = Get-AgentContainedPath $Destination ([string]$entry.path)
            if ((Test-Path -LiteralPath $obsolete -PathType Leaf) -and ($Force -or (Get-FileHash $obsolete -Algorithm SHA256).Hash -eq [string]$entry.sha256)) {
                if ($PSCmdlet.ShouldProcess($obsolete,'Remove obsolete managed skill file')) { Remove-Item -LiteralPath $obsolete -Force }
            }
        }
    }
    $addedExcludeEntries = @($old.addedExcludeEntries | Where-Object { $_ })
    $excludePath = $null
    if ($WorkspaceExclude) {
        $relativeDestination = Get-Relative $WorkspaceExclude.GitRoot $Destination
        $excludeEntry = "/$($relativeDestination.Replace('\','/').Trim('/'))/"
        $excludePath = $WorkspaceExclude.ExcludePath
        $existingExcludes = if (Test-Path -LiteralPath $excludePath -PathType Leaf) { @(Get-Content -LiteralPath $excludePath) } else { @() }
        if ($excludeEntry -notin $existingExcludes) {
            if ($PSCmdlet.ShouldProcess($excludePath,"Add local exclusion $excludeEntry")) {
                $excludeParent = Split-Path -Parent $excludePath
                if ($excludeParent -and -not (Test-Path -LiteralPath $excludeParent -PathType Container)) { New-Item -ItemType Directory -Path $excludeParent -Force | Out-Null }
                Add-Content -LiteralPath $excludePath -Value $excludeEntry
                $addedExcludeEntries += $excludeEntry
            }
        }
    }
    $metadata = [ordered]@{ schemaVersion='3.0'; skillName=$Name; pluginName=$Package.PluginName; pluginVersion=$Package.PluginVersion; repository=$Package.Repository; sourcePath="plugins/$($Package.PluginName)/skills/$Name"; managedFiles=$managed; excludePath=$excludePath; addedExcludeEntries=$addedExcludeEntries; unityCliRequiredVersion=if($script:unityCliState){[string]$script:unityCliState.Contract.requiredVersion}else{$null}; unityCliRecommendedVersion=if($script:unityCliState){[string]$script:unityCliState.Contract.requiredVersion}else{$null}; unityCliClassification=if($script:unityCliState){[string]$script:unityCliState.Classification}else{$null}; unityCliOperationsValidated=$false; unityCliDetectedVersion=if($script:unityCliState){[string]$script:unityCliState.DetectedVersion}else{$null}; unityCliPath=if($script:unityCliState){[string]$script:unityCliState.Path}else{$null}; unityCliDetectionError=if($script:unityCliState){[string]$script:unityCliState.DetectionError}else{$null} }
    $json = $metadata | ConvertTo-Json -Depth 10
    if (-not (Test-Path -LiteralPath $oldMetadataPath) -or [IO.File]::ReadAllText($oldMetadataPath).TrimEnd() -cne $json.TrimEnd()) {
        [IO.File]::WriteAllText($oldMetadataPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }
}
function Resolve-Project([string]$Explicit,[string]$Start,[string]$Repo,[int]$Depth) {
    if ($Explicit) {
        $root = FullPath ((Resolve-Path -LiteralPath $Explicit).Path)
        if (-not (IsUnityRoot $root)) { throw "UnityProjectRoot is not a Unity project; expected Assets, Packages, and ProjectSettings (or use -AllowLegacyProjectRoot): $root" }
        return $root
    }
    $base = if ($Start) { FullPath ((Resolve-Path -LiteralPath $Start).Path) } elseif ($Scope -eq 'Workspace' -and $Repo) { FullPath ((Resolve-Path -LiteralPath $Repo).Path) } else { FullPath (Get-Location).Path }
    if (Test-Path -LiteralPath $base -PathType Leaf) { $base = Split-Path $base -Parent }
    $found = New-Object 'System.Collections.Generic.HashSet[string]' ((Get-AgentPathComparer))
    $cursor=$base; while ($true) { if (IsUnityRoot $cursor) { [void]$found.Add($cursor) }; $parent=Split-Path $cursor -Parent; if (-not $parent -or $parent -eq $cursor) { break }; $cursor=$parent }
    $skip = @('Library','Temp','Logs','Obj','Build','Builds','Packages','.git','.vs','node_modules')
    $queue = New-Object System.Collections.Queue; $queue.Enqueue([pscustomobject]@{ Path=$base; Level=0 })
    while ($queue.Count) {
        $item=$queue.Dequeue(); if ($item.Level -gt $Depth) { continue }
        foreach ($dir in @(Get-ChildItem -LiteralPath $item.Path -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($skip -contains $dir.Name -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            if ($dir.Name -eq 'Assets') { $candidate=FullPath (Split-Path $dir.FullName -Parent); if (IsUnityRoot $candidate) { [void]$found.Add($candidate) } }
            $queue.Enqueue([pscustomobject]@{Path=$dir.FullName;Level=$item.Level+1})
        }
    }
    $result=@($found | Sort-Object); if ($result.Count -eq 0) { throw "Could not find a Unity project below or above $base within SearchDepth $Depth." }; if ($result.Count -gt 1) { throw "Multiple Unity projects found; pass -UnityProjectRoot explicitly. Candidates: $($result -join ', ')" }; $result[0]
}

if (-not $IsWindows -and ($InstallUnityCli -or $ReplaceUnityCli)) { throw 'Automatic Unity CLI installation is Windows-only. Install the CLI separately and pass -UnityCliPath if needed.' }
if($ReplaceUnityCli -and -not $InstallUnityCli){throw '-ReplaceUnityCli requires -InstallUnityCli.'}
if ($InstallUnityPipeline -or $ReplaceUnityPipeline -or $PSBoundParameters.ContainsKey('UnityPipelineVersion')) {
    if ($Name -ne 'unity-scene-context' -or -not $SetupProject) { throw 'Pipeline options require -Name unity-scene-context and -SetupProject.' }
}
$package=Get-SkillSource $Name
if ($Name -eq 'unity-scene-context') {
    Import-Module (Join-Path $package.Source 'scripts/unity-pipeline-install.psm1') -Force -DisableNameChecking
    Assert-ScenePipelineArguments $InstallUnityPipeline $ReplaceUnityPipeline $UnityPipelineVersion ($PSBoundParameters.ContainsKey('UnityPipelineVersion'))
}
$script:unityCliState=Get-UnityCliState $package
if($script:unityCliState -and $script:unityCliState.Classification -eq 'newerUntested'){Write-Warning 'This Unity CLI version is untested. Declared operations will be probed and responses validated at runtime. Installation does not validate responses.'}
if (($PSBoundParameters.ContainsKey('UnityProjectRoot') -or $PSBoundParameters.ContainsKey('StartPath') -or $PSBoundParameters.ContainsKey('SearchDepth') -or $PSBoundParameters.ContainsKey('WaitForReadySeconds') -or $PSBoundParameters.ContainsKey('AllowLegacyProjectRoot')) -and -not $SetupProject) { throw 'UnityProjectRoot, StartPath, SearchDepth, WaitForReadySeconds, and AllowLegacyProjectRoot require -SetupProject.' }
if ($UnityProjectRoot -and $StartPath) { throw 'UnityProjectRoot and StartPath are mutually exclusive.' }
$providers=if($Provider -eq 'All'){@('Agents','Claude')}else{@($Provider)}; $destinations=[Collections.Hashtable]::new((Get-AgentPathComparer))
foreach ($providerName in $providers) {
    $installRoot = if ($Scope -eq 'Workspace') { FullPath $RepoRoot } else { ConvertTo-AgentFullPath ([Environment]::GetFolderPath('UserProfile')) }
    $destination = Assert-AgentPathWithinRoot -Root $installRoot -Path (Join-Path (Get-SkillsRoot $providerName $Scope $RepoRoot) $Name)
    if (-not $destinations.ContainsKey($destination)) { $destinations[$destination] = @() }
    $destinations[$destination] += $providerName
}
foreach($d in $destinations.Keys){Test-SkillPreflight $package.Source $d $Force}
$workspaceExclude = Get-WorkspaceExclude $RepoRoot
$project=$null
$pipelineForward = @()
if ($InstallUnityPipeline) { $pipelineForward += '-InstallUnityPipeline' }
if ($ReplaceUnityPipeline) { $pipelineForward += '-ReplaceUnityPipeline' }
if ($PSBoundParameters.ContainsKey('UnityPipelineVersion')) { $pipelineForward += @('-UnityPipelineVersion', $UnityPipelineVersion) }
if($SetupProject){
    $project=Resolve-Project $UnityProjectRoot $StartPath $RepoRoot $SearchDepth
    $projectInstaller=Join-Path $package.Source 'scripts/install-project.ps1'
    if(-not(Test-Path -LiteralPath $projectInstaller -PathType Leaf)){throw "Project installer is missing: $projectInstaller"}
    $preflight=@('-UnityProjectRoot',$project,'-WhatIf') + $pipelineForward
    if($Force){$preflight += '-Force'}
    if($AllowLegacyProjectRoot){$preflight += '-AllowLegacyProjectRoot'}
    $preview = & (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $projectInstaller @preflight
    if($LASTEXITCODE -ne 0){throw 'Unity exporter preflight failed; no skill or project files were changed.'}
    if ($WhatIfPreference) { $preview | Write-Host }
}
# External CLI installation follows all skill and project customization checks.
if($script:unityCliState -and (-not $script:unityCliState.Compatible -or ($ReplaceUnityCli -and $script:unityCliState.DetectedVersion -ne $script:unityCliState.Contract.requiredVersion))){$script:unityCliState=Install-RequiredUnityCli $script:unityCliState $package}
foreach($d in $destinations.Keys){Install-Skill $package.Source $d $package $workspaceExclude;Write-Host ("Installed {0} for {1} at {2}" -f $Name,($destinations[$d]-join ', '),$d)}
if($SetupProject -and -not $WhatIfPreference){
    $action = 'Install Unity Scene Context exporter'
    if ($InstallUnityPipeline) { $action += ' with optional Pipeline setup. Unity CLI may install or update the unity-pipeline skill in agent clients if it lacks the --no-skill option.' }
    if($PSCmdlet.ShouldProcess($project,$action)){
        $projectArguments=@('-UnityProjectRoot',$project,'-WaitForReadySeconds',$WaitForReadySeconds) + $pipelineForward
        if($Force){$projectArguments += '-Force'}
        if($AllowLegacyProjectRoot){$projectArguments += '-AllowLegacyProjectRoot'}
        $cliPath = if ($script:unityCliState -and $script:unityCliState.Path) { $script:unityCliState.Path } else { $UnityCliPath }
        if ($cliPath) { $projectArguments += @('-UnityCliPath', $cliPath) }
        & (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $projectInstaller @projectArguments
        if($LASTEXITCODE -ne 0){exit $LASTEXITCODE}
    }
}
