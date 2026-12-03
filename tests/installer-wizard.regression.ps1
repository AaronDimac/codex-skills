#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$repository=Split-Path $PSScriptRoot
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('wizard-tests-'+[guid]::NewGuid().ToString('N'))
$assertions=0
$previousDataRoot=$env:AGENT_SKILLS_INSTALLER_DATA_ROOT
$previousPath=$env:PATH
$env:AGENT_SKILLS_INSTALLER_DATA_ROOT=Join-Path $fixture 'installer-data'
function Check($Condition,[string]$Message){$script:assertions++;if(-not $Condition){throw $Message}}
function Call-Backend([string]$Action,$Request){
    $path=Join-Path $fixture 'request.json';$Request|ConvertTo-Json -Depth 30|Set-Content -LiteralPath $path -Encoding utf8NoBOM
    $lines=@(& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File "$fixture/source/scripts/invoke-skill-installer.ps1" -Action $Action -RequestPath $path)
    $results=@($lines|ForEach-Object {$_|ConvertFrom-Json}|Where-Object type -eq result)
    if($results.Count -ne 1){throw "Expected one result: $lines"};$results[0].data
}
try{
    $source="$fixture/source";$workspace="$fixture/workspace with spaces & café"
    foreach($path in @("$source/scripts","$source/.agents/plugins","$source/plugins/sample/.codex-plugin","$source/plugins/sample/skills/sample",$workspace)){New-Item -ItemType Directory -Path $path -Force|Out-Null}
    foreach($file in @('agent-platform.psm1','agent-skill-installation.psm1','invoke-skill-installer.ps1','invoke-installer-child.ps1','install-agent-skill.ps1')){Copy-Item -LiteralPath "$repository/scripts/$file" -Destination "$source/scripts"}
    '{"name":"fixture","plugins":[{"name":"sample"}]}'|Set-Content "$source/.agents/plugins/marketplace.json"
    '{"name":"sample","version":"1.0.0","skills":"./skills/","interface":{"displayName":"Sample"},"description":"Fixture"}'|Set-Content "$source/plugins/sample/.codex-plugin/plugin.json"
    'first version'|Set-Content "$source/plugins/sample/skills/sample/SKILL.md"
    'managed obsolete file'|Set-Content "$source/plugins/sample/skills/sample/obsolete.txt"
    $request=@{schemaVersion=1;skills=@('sample');providers=@('Codex','Agents','Gemini');codexRoute='portable';scope='Workspace';repoRoot=$workspace;setupProject=$false}
    $plan=Call-Backend plan $request
    Check ($plan.operations.Count -eq 2) 'Deduplicate shared Codex/Agents destinations.'
    Check (-not(Test-Path "$workspace/.agents")) 'Plan must not install files.'
    $request.planId=$plan.planId;$result=Call-Backend apply $request
    Check ($result.status -eq 'completed') "First install failed: $($result.message)"
    Check (Test-Path "$workspace/.agents/skills/sample/SKILL.md") 'First client installed.'
    Check (Test-Path "$workspace/.gemini/skills/sample/SKILL.md") 'Second client installed.'
    $plan=Call-Backend plan $request
    Check (@($plan.operations.files|Where-Object state -ne same).Count -eq 0) 'Repeat install unchanged.'
    'second version'|Set-Content "$source/plugins/sample/skills/sample/SKILL.md"
    $plan=Call-Backend plan $request
    Check (@($plan.operations.files|Where-Object state -eq update).Count -eq 2) 'Unmodified managed files updatable.'
    $request.planId=$plan.planId;$result=Call-Backend apply $request
    Check ($result.status -eq 'completed') "Update failed: $($result.message)"
    Remove-Item -LiteralPath "$source/plugins/sample/skills/sample/obsolete.txt"
    $plan=Call-Backend plan $request;$request.planId=$plan.planId
    Check (@($plan.operations.files|Where-Object state -eq obsolete).Count -eq 2) 'Plan obsolete managed-file removal.'
    $result=Call-Backend apply $request
    Check ($result.status -eq 'completed' -and -not(Test-Path "$workspace/.agents/skills/sample/obsolete.txt")) 'Remove obsolete managed files.'
    'my customization'|Set-Content "$workspace/.agents/skills/sample/SKILL.md"
    'unknown'|Set-Content "$workspace/.agents/skills/sample/local.txt"
    $plan=Call-Backend plan $request;$request.planId=$plan.planId
    Check (@($plan.operations.files|Where-Object state -eq conflict).Count -eq 1) 'Detect customization.'
    $blocked=Call-Backend apply $request
    Check ($blocked.status -eq 'failed' -and $blocked.message -match 'approval') 'Block unapproved replacement.'
    Check ((Get-Content "$workspace/.agents/skills/sample/SKILL.md") -eq 'my customization') 'Preserve blocked customization.'
    $request.replaceFiles=@("$workspace/.agents/skills/sample/SKILL.md");$result=Call-Backend apply $request
    Check ($result.status -eq 'completed') "Approved replacement failed: $($result.message)"
    $expectedPath=[IO.Path]::GetFullPath("$workspace/.agents/skills/sample/SKILL.md")
    $backup=@(Get-Content (Join-Path $result.backupRoot 'files.ndjson')|ForEach-Object {$_|ConvertFrom-Json}|Where-Object original -eq $expectedPath)
    Check ($backup.Count -eq 1 -and (Get-Content -LiteralPath $backup[0].backup) -eq 'my customization') 'Back up customized content.'
    Check ((Get-Content "$workspace/.agents/skills/sample/local.txt") -eq 'unknown') 'Preserve unknown files.'
    'new source file'|Set-Content "$source/plugins/sample/skills/sample/local.txt"
    $plan=Call-Backend plan $request
    Check (@($plan.operations.files|Where-Object { $_.state -eq 'conflict' -and $_.relative -eq 'local.txt' }).Count -eq 1) 'Protect untracked files that collide with new source files.'
    Remove-Item -LiteralPath "$source/plugins/sample/skills/sample/local.txt"
    $plan=Call-Backend plan $request;$request.planId=$plan.planId
    'changed after review'|Set-Content "$workspace/.agents/skills/sample/SKILL.md"
    $stale=Call-Backend apply $request
    Check ($stale.status -eq 'failed' -and $stale.message -match 'changed') 'Reject stale plans.'
    $plan=Call-Backend plan $request;$request.planId=$plan.planId
    $request.cancelPath="$fixture/stop";New-Item -ItemType File -Path $request.cancelPath|Out-Null
    $cancelled=Call-Backend apply $request
    Check ($cancelled.status -eq 'cancelled' -and $cancelled.completed.Count -eq 0) 'Cancel before next operation.'
    $request.Remove('cancelPath');$request.Remove('replaceFiles')
    $path="$workspace/.agents/skills/sample/.agent-skill-installation.json";$metadata=Get-Content -Raw -LiteralPath $path|ConvertFrom-Json
    $metadata.managedFiles[0].path='../../escape.txt';$metadata|ConvertTo-Json -Depth 10|Set-Content -LiteralPath $path
    $invalid=Call-Backend plan $request
    Check ($invalid.status -eq 'failed' -and $invalid.message -match 'escapes') 'Reject traversal in managed metadata.'
    # Mock the public Codex CLI rather than touching a real user's marketplace registration.
    $mock="$fixture/mock";New-Item -ItemType Directory -Path $mock|Out-Null
    $broken=Join-Path $fixture 'broken-shim'
    New-Item -ItemType Directory -Path $broken | Out-Null
    '@exit /b 4' | Set-Content -LiteralPath (Join-Path $broken 'codex.cmd')
    $isolatedPath=$previousPath -split ';' | Where-Object {
        $_ -and -not (Test-Path -LiteralPath (Join-Path $_.Trim('"') 'codex.exe')) -and -not (Test-Path -LiteralPath (Join-Path $_.Trim('"') 'codex.cmd'))
    }
    $env:PATH=(@($broken,$mock)+$isolatedPath) -join ';'
    $env:WIZARD_CODEX_STATE="$fixture/codex-state.json"
    @'
param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest)
$state=if(Test-Path $env:WIZARD_CODEX_STATE){Get-Content -Raw $env:WIZARD_CODEX_STATE|ConvertFrom-Json -AsHashtable}else{@{root='C:\different-source';installed=$false}}
if($Rest[1] -eq 'marketplace'){
    switch($Rest[2]){
        list { @{marketplaces=@(@{name='fixture';root=$state.root})}|ConvertTo-Json -Depth 5 }
        remove { $state.root=$null; '{}' }
        add { $state.root=$Rest[3]; '{}' }
    }
}elseif($Rest[1] -eq 'list'){
    @{installed=@(if($state.installed){@{name='sample';marketplaceName='fixture';version='1.0.0';enabled=$true}})}|ConvertTo-Json -Depth 5
}elseif($Rest[1] -eq 'add'){$state.installed=$true;'{}'}
$state|ConvertTo-Json|Set-Content $env:WIZARD_CODEX_STATE
'@|Set-Content "$mock/fake-codex.ps1"
    "@echo off`r`n`"$(Join-Path $PSHOME 'pwsh.exe')`" -NoProfile -File `"$mock/fake-codex.ps1`" %*"|Set-Content "$mock/codex.cmd"
    $marketRequest=@{schemaVersion=1;skills=@('sample');providers=@('Codex');codexRoute='marketplace';scope='User';setupProject=$false}
    $marketPlan=Call-Backend plan $marketRequest
    Check ($marketPlan.status -ne 'failed') "Marketplace plan failed: $($marketPlan.message)"
    Check ([IO.Path]::GetFullPath($marketPlan.operations[0].codex) -eq [IO.Path]::GetFullPath((Join-Path $mock 'codex.cmd'))) 'Skip the failing Codex shim and use the working candidate.'
    Check ($marketPlan.operations[0].collision) 'Detect marketplace registration collision.'
    $marketRequest.planId=$marketPlan.planId
    $blocked=Call-Backend apply $marketRequest
    Check ($blocked.status -eq 'failed' -and $blocked.message -match 'approval') 'Require marketplace replacement consent.'
    $marketRequest.replaceMarketplace=$true;$installed=Call-Backend apply $marketRequest
    Check ($installed.status -eq 'completed' -and $installed.completed[0].verification.status -eq 'ready') "Marketplace install/verification failed: $($installed.message)"
    $state=Get-Content -Raw $env:WIZARD_CODEX_STATE|ConvertFrom-Json
    Check ([IO.Path]::GetFullPath($state.root) -eq [IO.Path]::GetFullPath($source)) 'Register selected persistent source.'
    # Exercise project result reporting without opening or modifying an actual Unity Editor.
    $project="$fixture/unity";foreach($folder in @('Assets','Packages','ProjectSettings')){New-Item -ItemType Directory -Path "$project/$folder" -Force|Out-Null}
    '{"dependencies":{}}'|Set-Content "$project/Packages/manifest.json"
    $skill="$source/plugins/sample/skills/sample";New-Item -ItemType Directory -Path "$skill/scripts","$skill/exporter" -Force|Out-Null
    'fixture C# payload'|Set-Content "$skill/exporter/Exporter.cs"
    '{"requiredVersion":"1.0.0"}'|Set-Content "$skill/dependency.json"
    '{"schemaVersion":1,"platforms":["windows-x64"],"projectSetup":{"kind":"unity","skill":"sample","script":"skills/sample/scripts/install-project.ps1","exporterSource":"skills/sample/exporter","dependencyContract":"skills/sample/dependency.json"}}'|Set-Content "$source/plugins/sample/installation.json"
    @'
#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding(SupportsShouldProcess)]param([string]$UnityProjectRoot,[switch]$Force,[int]$WaitForReadySeconds,[switch]$InstallUnityPipeline)
if($WhatIfPreference){return}
if($env:WIZARD_FAIL_PROJECT){exit 8}
$destination=Join-Path $UnityProjectRoot 'Assets/Editor/AgentContext';$metadata=Join-Path $UnityProjectRoot 'Library/AgentContext'
New-Item -ItemType Directory -Path $destination,$metadata -Force|Out-Null
Copy-Item "$PSScriptRoot/../exporter/Exporter.cs" $destination -Force
@{managedFiles=@(@{path='Exporter.cs';sha256=(Get-FileHash "$destination/Exporter.cs").Hash});pipeline=@{state=if($InstallUnityPipeline){'failed'}else{'notRequested'}}}|ConvertTo-Json -Depth 5|Set-Content "$metadata/.agent-project-installation.json"
'@|Set-Content "$skill/scripts/install-project.ps1"
    'exit 1'|Set-Content "$skill/scripts/invoke-agent-context.ps1"
    $unityRequest=@{schemaVersion=1;skills=@('sample');providers=@('Agents');codexRoute='portable';scope='Workspace';repoRoot=$project;setupProject=$true;unityProjectRoot=$project}
    $unityPlan=Call-Backend plan $unityRequest;$unityRequest.planId=$unityPlan.planId
    Check (-not(Test-Path "$project/Assets/Editor")) 'Unity project planning must be read-only.'
    $unityResult=Call-Backend apply $unityRequest
    Check ($unityResult.status -eq 'completed' -and $unityResult.completed[-1].verification.status -eq 'activationPending') "Closed Editor must report activation pending: $($unityResult.message)"
    $unityRequest.installUnityPipeline=$true;$unityPlan=Call-Backend plan $unityRequest;$unityRequest.planId=$unityPlan.planId
    $unityResult=Call-Backend apply $unityRequest
    Check ($unityResult.status -eq 'completed' -and $unityResult.completed[-1].verification.status -eq 'warning') 'Optional Pipeline failure must preserve successful core setup.'
    Check (Test-Path "$project/Assets/Editor/AgentContext/Exporter.cs") 'Core exporter remains installed after optional failure.'
    $env:WIZARD_FAIL_PROJECT='1';$unityRequest.installUnityPipeline=$false
    $unityPlan=Call-Backend plan $unityRequest;$unityRequest.planId=$unityPlan.planId
    $partial=Call-Backend apply $unityRequest
    Check ($partial.status -eq 'failed' -and $partial.completed.Count -eq 1 -and $partial.failedOperation.kind -eq 'project') 'Preserve and identify completed steps after a project failure.'
    Remove-Item Env:WIZARD_FAIL_PROJECT
    $unityPlan=Call-Backend plan $unityRequest;$unityRequest.planId=$unityPlan.planId
    $held=[IO.File]::Open((Join-Path $env:AGENT_SKILLS_INSTALLER_DATA_ROOT 'installation.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{$locked=Call-Backend apply $unityRequest;Check ($locked.status -eq 'failed' -and $locked.completed.Count -eq 0) 'Reject competing installer processes.'}finally{$held.Dispose()}
    $env:PATH=$mock
    $noGit="$fixture/no-git-workspace";New-Item -ItemType Directory -Path $noGit|Out-Null
    $noGitRequest=@{schemaVersion=1;skills=@('sample');providers=@('Agents');codexRoute='portable';scope='Workspace';repoRoot=$noGit;setupProject=$false}
    $noGitPlan=Call-Backend plan $noGitRequest;$noGitRequest.planId=$noGitPlan.planId
    $noGitResult=Call-Backend apply $noGitRequest
    Check ($noGitResult.status -eq 'completed') "Workspace install without Git failed: $($noGitResult.message)"
    Write-Host "Wizard fixture tests passed ($assertions assertions)."
}finally{
    $env:AGENT_SKILLS_INSTALLER_DATA_ROOT=$previousDataRoot
    $env:PATH=$previousPath
    Remove-Item Env:WIZARD_CODEX_STATE -ErrorAction SilentlyContinue
    Remove-Item Env:WIZARD_FAIL_PROJECT -ErrorAction SilentlyContinue
    $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+'\'
    if($full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $full -Recurse -Force}
}
