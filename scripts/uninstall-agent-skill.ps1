#requires -Version 7.6
#requires -PSEdition Core
<## Removes only files recorded by the v3 installers. Generated Unity context is opt-in. #>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$true)][ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')][string]$Name,
    [Parameter(Mandatory=$true)][ValidateSet('Codex','Claude','Gemini','Copilot','Cursor','OpenCode','Agents','All')][string]$Provider,
    [ValidateSet('User','Workspace')][string]$Scope='User', [string]$RepoRoot, [switch]$Force,
    [switch]$RemoveProjectSetup, [switch]$RemoveGeneratedContext,
    [string]$UnityProjectRoot, [string]$StartPath, [ValidateRange(0,12)][int]$SearchDepth=6
)
Import-Module (Join-Path $PSScriptRoot 'agent-skill-installation.psm1') -Force
$ErrorActionPreference='Stop'
function FullPath([string]$p){(ConvertTo-AgentFullPath $p)}
function SkillsRoot([string]$p){if($Scope -eq 'Workspace'){$b=(Resolve-Path -LiteralPath $RepoRoot).Path;switch($p){'Claude'{Join-Path $b '.claude/skills'};'Gemini'{Join-Path $b '.gemini/skills'};'Copilot'{Join-Path $b '.github/skills'};'Cursor'{Join-Path $b '.cursor/skills'};'OpenCode'{Join-Path $b '.opencode/skills'};{$_ -in @('Codex','Agents')}{Join-Path $b '.agents/skills'}}}else{$b=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile);switch($p){'Codex'{Join-Path $b '.agents/skills'};'Claude'{Join-Path $b '.claude/skills'};'Gemini'{Join-Path $b '.gemini/skills'};'Copilot'{Join-Path $b '.copilot/skills'};'Cursor'{Join-Path $b '.cursor/skills'};'OpenCode'{Join-Path $b '.config/opencode/skills'};'Agents'{Join-Path $b '.agents/skills'}}}}
function Under([string]$root,[string]$path){try{[void](Assert-AgentPathWithinRoot -Root $root -Path $path);return $true}catch{return $false}}
function RemoveRecorded([string]$root,[object]$metadata){if(-not $metadata){return};foreach($entry in @($metadata.managedFiles)){ $path=Join-Path $root ([string]$entry.path);if(-not(Under $root $path)){Write-Warning "Preserving out-of-bound managed path: $path";continue};if(-not(Test-Path -LiteralPath $path -PathType Leaf)){continue};$hash=(Get-FileHash $path -Algorithm SHA256).Hash;if($Force -or $hash -eq [string]$entry.sha256){if($PSCmdlet.ShouldProcess($path,'Remove managed file')){Remove-Item -LiteralPath $path -Force}}else{Write-Warning "Preserving customized managed file: $path"}};if($PSCmdlet.ShouldProcess($root,'Remove empty managed directories')){Get-ChildItem -LiteralPath $root -Directory -Recurse -Force -ErrorAction SilentlyContinue|Sort-Object FullName -Descending|Where-Object{@(Get-ChildItem -LiteralPath $_.FullName -Force).Count -eq 0}|Remove-Item -Force -ErrorAction SilentlyContinue}}
function RemoveRecordedExcludes([object]$metadata,[string]$workspace,[string[]]$managedPaths,[string]$ignorePath,[switch]$ValidateOnly){
    if(-not $metadata.excludePath -or -not $metadata.addedExcludeEntries){return}
    if(-not $workspace){throw 'Recorded Git exclusions have no workspace; refusing removal.'}
    $expected=Get-AgentGitExclude $workspace
    if(-not $expected){
        if(-not $ValidateOnly){Write-Warning 'Cannot resolve the worktree Git exclusion path; preserving current Git exclusions for manual review.'}
        return
    }
    $matchingExclude=Test-AgentPathEqual $expected ([string]$metadata.excludePath)
    if($matchingExclude){Assert-AgentPlainPath ([string]$metadata.excludePath)}
    $top=[string](& git -C $workspace rev-parse --show-toplevel)
    if($LASTEXITCODE -ne 0 -or -not $top){throw 'Cannot resolve the Git worktree root.'}
    $top=FullPath $top.Trim()
    $allowed=@{}
    foreach($managed in $managedPaths){
        $directory=$managed.EndsWith('/')
        $path=Assert-AgentPathWithinRoot -Root $top -Path $managed.TrimEnd('/')
        $relative=[IO.Path]::GetRelativePath($top,$path).Replace('\','/')
        $allowed['/' + $relative + $(if($directory){'/'})]=$path
    }
    foreach($entry in @($metadata.addedExcludeEntries)){if($entry -cnotin $allowed.Keys){throw "Unexpected recorded Git exclusion: $entry"}}
    if(-not $matchingExclude){
        if(-not $ValidateOnly){Write-Warning 'Recorded Git exclusion path does not match this worktree; preserving current Git exclusions for manual review.'}
        return
    }
    if($ValidateOnly){return}
    if(-not(Test-Path -LiteralPath $expected -PathType Leaf)){return}
    # Latin-1 maps bytes one-to-one, preserving unrelated text, encodings, and line endings.
    $encoding=[Text.Encoding]::Latin1
    $content=$encoding.GetString([IO.File]::ReadAllBytes($expected))
    $original=$content
    foreach($entry in @($metadata.addedExcludeEntries)){
        $managedPath=$allowed[$entry]
        $remaining=if(Test-Path -LiteralPath $managedPath -PathType Container){
            @((Get-ChildItem -LiteralPath $managedPath -Force -ErrorAction Stop) | Where-Object {-not $ignorePath -or -not [string]::Equals($_.FullName,$ignorePath,(Get-AgentPathComparison))}).Count -gt 0
        }else{Test-Path -LiteralPath $managedPath}
        if($remaining){
            if($WhatIfPreference){Write-Warning "Git exclusion will be retained if content remains after removal: $entry"}
            else{Write-Warning "Preserving Git exclusion because content remains: $entry";continue}
        }
        $rawEntry=$encoding.GetString([Text.Encoding]::UTF8.GetBytes([string]$entry))
        $line=[regex]::Escape($rawEntry)
        $marked=[regex]::new('(?m)^# agent-skills-managed(?:\r\n|\n|\r)' + $line + '(?:\r\n|\n|\r|$)')
        if($marked.IsMatch($content)){$content=$marked.Replace($content,'')}
        elseif([regex]::IsMatch($content,'(?m)^' + $line + '(?:\r\n|\n|\r|$)')){Write-Warning "Preserving unmarked Git exclusion; review it manually: $entry"}
    }
    if($content -cne $original -and $PSCmdlet.ShouldProcess($expected,'Remove installer-added Git exclusions')){
        [IO.File]::WriteAllBytes($expected,$encoding.GetBytes($content))
    }
}
$providers=if($Provider -eq 'All'){@('Agents','Claude')}else{@($Provider)}
$roots=[Collections.Hashtable]::new((Get-AgentPathComparer))
foreach($p in $providers){
    $installRoot=if($Scope -eq 'Workspace'){FullPath $RepoRoot}else{ConvertTo-AgentFullPath ([Environment]::GetFolderPath('UserProfile'))}
    $root=Assert-AgentPathWithinRoot -Root $installRoot -Path (Join-Path (SkillsRoot $p) $Name)
    if(-not $roots.ContainsKey($root)){$roots[$root]=@()}
    $roots[$root]+=$p
}
foreach($root in $roots.Keys){
    $metadataPath=Join-Path $root '.agent-skill-installation.json'
    [void](Assert-AgentPathWithinRoot -Root $root -Path $metadataPath)
    if(-not(Test-Path -LiteralPath $metadataPath -PathType Leaf)){Write-Warning "No installation metadata found at $root; nothing removed.";continue}
    $metadata=Get-Content -Raw -LiteralPath $metadataPath|ConvertFrom-Json
    $workspace=if($Scope -eq 'Workspace'){$RepoRoot}else{''}
    $managedPaths=@("$root/")
    RemoveRecordedExcludes $metadata $workspace $managedPaths $metadataPath -ValidateOnly
    RemoveRecorded $root $metadata
    RemoveRecordedExcludes $metadata $workspace $managedPaths $metadataPath
    if((Test-Path -LiteralPath $metadataPath -PathType Leaf) -and $PSCmdlet.ShouldProcess($metadataPath,'Remove installation metadata')){Remove-Item -LiteralPath $metadataPath -Force}
}
if($RemoveProjectSetup -or $RemoveGeneratedContext){
    if(-not $UnityProjectRoot -and $StartPath){
        $resolver=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/resolve-unity-project-root.ps1'
        $resolved=& (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $resolver -StartPath $StartPath -SearchDepth $SearchDepth
        if($LASTEXITCODE -ne 0){throw 'Unity project root resolution failed.'}
        $UnityProjectRoot=[string]($resolved|Select-Object -Last 1)
    }
    if(-not $UnityProjectRoot){throw 'UnityProjectRoot or StartPath is required with -RemoveProjectSetup or -RemoveGeneratedContext.'}
    $project=FullPath ((Resolve-Path -LiteralPath $UnityProjectRoot).Path)
    $context=Join-Path $project 'Library/AgentContext'
    $metaPath=Join-Path $context '.agent-project-installation.json'
    [void](Assert-AgentPathWithinRoot -Root $project -Path $metaPath)
    $meta=if(Test-Path -LiteralPath $metaPath -PathType Leaf){Get-Content -Raw -LiteralPath $metaPath|ConvertFrom-Json}else{$null}
    $exporterRoot=Join-Path $project 'Assets/Editor/AgentContext'
    $managedPaths=@("$exporterRoot/","$exporterRoot.meta","$context/",(Join-Path $project 'Assets/Editor.meta'))
    if($RemoveProjectSetup -and $meta){
        RemoveRecordedExcludes $meta $project $managedPaths $metaPath -ValidateOnly
        foreach($entry in @($meta.managedFiles)){
            $path=Join-Path $exporterRoot ([string]$entry.path)
            if(-not(Under $exporterRoot $path)){Write-Warning "Preserving out-of-bound exporter path: $path";continue}
            if(Test-Path -LiteralPath $path -PathType Leaf){
                $hash=(Get-FileHash $path -Algorithm SHA256).Hash
                if($Force -or $hash -eq [string]$entry.sha256){
                    if($PSCmdlet.ShouldProcess($path,'Remove managed exporter file')){Remove-Item -LiteralPath $path -Force}
                }else{Write-Warning "Preserving customized exporter file: $path"}
            }
        }
    }
    if($RemoveGeneratedContext -and (Test-Path -LiteralPath $context)){
        if(-not(Under $project $context)){throw "Refusing to remove linked runtime context: $context"}
        if($PSCmdlet.ShouldProcess($context,'Remove generated Library/AgentContext data')){Remove-Item -LiteralPath $context -Recurse -Force}
    }
    if($RemoveProjectSetup -and $meta){
        RemoveRecordedExcludes $meta $project $managedPaths $metaPath
        if((Test-Path -LiteralPath $metaPath -PathType Leaf) -and $PSCmdlet.ShouldProcess($metaPath,'Remove project installation metadata')){Remove-Item -LiteralPath $metaPath -Force}
    }
}
