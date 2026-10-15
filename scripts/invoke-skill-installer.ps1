#requires -Version 7.6
#requires -PSEdition Core
<## Version-1 NDJSON adapter. The final record has type=result; preceding records are progress/log. #>
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('inspect','plan','apply','verify')][string]$Action,
    [Parameter(Mandatory)][string]$RequestPath)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-skill-installation.psm1') -Force
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$completed = [Collections.Generic.List[object]]::new()
$activeOperation=$null

function Emit([string]$Type, $Data) {
    [Console]::WriteLine((@{schemaVersion=1; type=$Type; data=$Data} | ConvertTo-Json -Depth 40 -Compress))
}
function Hash-Text([string]$Text) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}
function Invoke-Child([string]$Path, $Parameters, [string[]]$Arguments, [int]$TimeoutSeconds=600) {
    $temp = Join-Path ([IO.Path]::GetTempPath()) ('skill-child-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        @{path=$Path;parameters=$Parameters;arguments=$Arguments} | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $temp -Encoding utf8NoBOM
        $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME 'pwsh.exe'))
        $info.UseShellExecute=$false; $info.CreateNoWindow=$true
        $info.RedirectStandardOutput=$true; $info.RedirectStandardError=$true
        $launch=@('-NoProfile','-ExecutionPolicy','Bypass','-File')
        if([IO.Path]::GetExtension($Path) -eq '.ps1'){
            $launch+=$Path
            if($Parameters){foreach($key in @($Parameters.Keys | Sort-Object)){
                if($Parameters[$key] -is [bool]){if($Parameters[$key]){$launch+="-$key"}}
                else{$launch+=@("-$key",[string]$Parameters[$key])}
            }}else{$launch+=@($Arguments)}
        }else{$launch+=@((Join-Path $PSScriptRoot 'invoke-installer-child.ps1'),'-RequestPath',$temp)}
        foreach ($arg in $launch) { $info.ArgumentList.Add($arg) }
        $p = [Diagnostics.Process]::Start($info)
        try {
            $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
            if (-not $p.WaitForExit($TimeoutSeconds*1000)) { $p.Kill($true); throw "Operation timed out: $Path" }
            $text = $out.GetAwaiter().GetResult(); $errorText = $err.GetAwaiter().GetResult()
            if ($text.Length + $errorText.Length -gt 4194304) { throw 'Installer output exceeded the 4 MiB limit.' }
            [pscustomobject]@{exitCode=$p.ExitCode; output=$text; error=$errorText}
        } finally { $p.Dispose() }
    } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
}
function Get-CodexState {
    $cmd = @(Get-Command codex.cmd,codex.exe -ErrorAction SilentlyContinue | Select-Object -First 1)
    if (-not $cmd.Count) { return @{available=$false;message='Codex CLI was not found. Choose portable installation or install Codex CLI.'} }
    try {
        $marketplaces = Invoke-Child $cmd[0].Source $null @('plugin','marketplace','list','--json') 30
        $plugins = Invoke-Child $cmd[0].Source $null @('plugin','list','--json') 30
        if ($marketplaces.exitCode -or $plugins.exitCode) { throw 'The installed CLI does not support marketplace JSON commands.' }
        @{available=$true;path=$cmd[0].Source;marketplaces=($marketplaces.output | ConvertFrom-Json).marketplaces;installed=($plugins.output | ConvertFrom-Json).installed}
    } catch { @{available=$false;message=$_.Exception.Message} }
}
function Get-Catalog {
    $marketplace = Get-Content -Raw -LiteralPath (Join-Path $root '.agents/plugins/marketplace.json') | ConvertFrom-Json
    foreach ($plugin in $marketplace.plugins) {
        if ($plugin.name -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { throw 'Invalid plugin name.' }
        $pluginRoot = Get-AgentContainedPath $root "plugins/$($plugin.name)"
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $pluginRoot '.codex-plugin/plugin.json') | ConvertFrom-Json
        $descriptor = $null
        if (Test-Path -LiteralPath (Join-Path $pluginRoot 'installation.json')) {
            $descriptor = Get-Content -Raw -LiteralPath (Join-Path $pluginRoot 'installation.json') | ConvertFrom-Json
            if ($descriptor.schemaVersion -ne 1 -or 'windows-x64' -notin $descriptor.platforms) { throw "Unsupported installation descriptor for $($plugin.name)." }
            if ($descriptor.projectSetup) {
                if ($descriptor.projectSetup.kind -ne 'unity') { throw 'Unsupported project setup kind.' }
                foreach ($key in @('script','exporterSource','dependencyContract')) { $null = Get-AgentContainedPath $pluginRoot ([string]$descriptor.projectSetup.$key) }
            }
        }
        $skillsRoot = Get-AgentContainedPath $pluginRoot ([string]$manifest.skills)
        foreach ($skill in @(Get-ChildItem -LiteralPath $skillsRoot -Directory | Sort-Object Name)) {
            if ($skill.Name -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$' -or -not (Test-Path -LiteralPath (Join-Path $skill.FullName 'SKILL.md'))) { throw 'Invalid skill directory.' }
            [pscustomobject]@{name=$skill.Name;plugin=$plugin.name;version=$manifest.version;displayName=$manifest.interface.displayName;description=$manifest.description;source=$skill.FullName;pluginRoot=$pluginRoot;installation=$descriptor}
        }
    }
}
function New-Plan($Request, $Catalog) {
    if ($Request.scope -notin @('User','Workspace')) { throw 'Scope must be User or Workspace.' }
    if (-not @($Request.skills).Count -or -not @($Request.providers).Count) { throw 'Choose at least one skill and one client.' }
    if ($Request.codexRoute -notin @('marketplace','portable')) { throw 'Choose marketplace or portable for Codex.' }
    if($Request.unityCliPath -and -not(Test-Path -LiteralPath $Request.unityCliPath -PathType Leaf)){throw 'Select an existing Unity CLI executable.'}
    $ops = [Collections.Generic.List[object]]::new(); $seen = @{}
    $codex = $null
    foreach ($name in @($Request.skills | Sort-Object -Unique)) {
        $skill = @($Catalog | Where-Object name -eq $name)
        if ($skill.Count -ne 1) { throw "Unknown or ambiguous skill: $name" }; $skill=$skill[0]
        foreach ($provider in @($Request.providers | Sort-Object -Unique)) {
            if ($provider -notin @('Codex','Claude','Gemini','Copilot','Cursor','OpenCode','Agents')) { throw "Unknown provider: $provider" }
            if ($provider -eq 'Codex' -and $Request.codexRoute -eq 'marketplace') {
                if ($Request.scope -eq 'Workspace') { throw 'Marketplace installation is user-scoped. Select portable for workspace installation.' }
                if (-not $codex) { $codex = Get-CodexState }
                if (-not $codex.available) { throw $codex.message }
                $marketplaceName = (Get-Content -Raw (Join-Path $root '.agents/plugins/marketplace.json') | ConvertFrom-Json).name
                $existing = @($codex.marketplaces | Where-Object name -eq $marketplaceName)
                $collision = @($existing | Where-Object { [IO.Path]::GetFullPath($_.root).TrimEnd('\','/') -ne $root.TrimEnd('\','/') }).Count -gt 0
                $installed = @($codex.installed | Where-Object { $_.name -eq $skill.plugin -and $_.marketplaceName -eq $marketplaceName } | Select-Object -First 1)
                $key = "marketplace:$($skill.plugin)"
                if (-not $seen[$key]) {
                    $ops.Add([ordered]@{kind='marketplace';name=$name;plugin=$skill.plugin;version=$skill.version;destination=$root;marketplace=$marketplaceName;codex=$codex.path;registered=($existing.Count -gt 0);collision=$collision;previousRoot=if($existing.Count){$existing[0].root}else{$null};installedVersion=if($installed.Count){$installed[0].version}else{$null};files=@()})
                    $seen[$key]=$true
                }
                continue
            }
            $destination = Join-Path (Get-AgentSkillsRoot $provider $Request.scope $Request.repoRoot) $name
            if ($seen[$destination]) { continue }; $seen[$destination]=$true
            $metadataPath = Join-Path $destination '.agent-skill-installation.json'
            $excludePath=if($Request.scope -eq 'Workspace'){Get-AgentGitExclude $Request.repoRoot}else{$null}
            $files = @(Get-AgentFilePlan $skill.source $destination $metadataPath -AllowManagedUpdates)
            $version=$null
            if (Test-Path -LiteralPath $metadataPath) { $version=(Get-Content -Raw -LiteralPath $metadataPath | ConvertFrom-Json).pluginVersion }
            $ops.Add([ordered]@{kind='portable';name=$name;plugin=$skill.plugin;version=$skill.version;provider=$provider;destination=$destination;metadataPath=$metadataPath;metadataHash=(Get-AgentHash $metadataPath);excludePath=$excludePath;excludeHash=if($excludePath){Get-AgentHash $excludePath}else{$null};installedVersion=$version;files=$files})
        }
        if ($Request.setupProject -and $skill.installation.projectSetup) {
            if ([string]::IsNullOrWhiteSpace($Request.unityProjectRoot)) { throw 'Select a Unity project folder for live inspection.' }
            $project = [IO.Path]::GetFullPath([string]$Request.unityProjectRoot)
            Assert-AgentPlainPath $project
            foreach ($folder in @('Assets','Packages','ProjectSettings')) { if (-not (Test-Path -LiteralPath (Join-Path $project $folder) -PathType Container)) { throw "Select the Unity folder containing Assets, Packages, and ProjectSettings. Missing: $folder" } }
            $setup=$skill.installation.projectSetup
            $destination=Join-Path $project 'Assets/Editor/AgentContext'
            $metadataPath=Join-Path $project 'Library/AgentContext/.agent-project-installation.json'
            $files=@(Get-AgentFilePlan (Get-AgentContainedPath $skill.pluginRoot $setup.exporterSource) $destination $metadataPath -TopLevelCSharp -AllowManagedUpdates)
            $contract=Get-AgentContainedPath $skill.pluginRoot $setup.dependencyContract
            $projectExclude=Get-AgentGitExclude $project
            $previewParameters=@{UnityProjectRoot=$project;Force=$true;WhatIf=$true}
            if($Request.installUnityPipeline){$previewParameters.InstallUnityPipeline=$true}
            if($Request.replaceUnityPipeline){$previewParameters.ReplaceUnityPipeline=$true}
            if($Request.unityPipelineVersion){$previewParameters.UnityPipelineVersion=$Request.unityPipelineVersion}
            $preview=Invoke-Child (Get-AgentContainedPath $skill.pluginRoot $setup.script) $previewParameters @() 30
            if($preview.exitCode){throw "Project preflight failed: $($preview.output)$($preview.error)"}
            if ($Request.installUnityCli) {
                $cliPath=[string]$Request.unityCliPath
                if (-not $cliPath) {
                    $matches=@(Get-Command unity.exe -CommandType Application -All -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -Unique)
                    if($matches.Count -gt 1){throw "Multiple Unity CLI executables were found. Select one explicitly: $($matches -join ', ')"}
                    if($matches.Count -eq 1){$cliPath=$matches[0]}
                }
                $cliVersion=$null
                if ($cliPath) { $run=Invoke-Child $cliPath $null @('--version') 30; if($run.exitCode -eq 0){$cliVersion=$run.output.Trim()} }
                $dependency=Get-Content -Raw -LiteralPath $contract | ConvertFrom-Json
                $ops.Add([ordered]@{kind='unityCli';name=$name;destination=if($cliPath){$cliPath}else{'User-global Unity CLI'};path=$cliPath;installedVersion=$cliVersion;version=$dependency.requiredVersion;contract=$contract;replace=[bool]$Request.replaceUnityCli;files=@()})
            }
            $ops.Add([ordered]@{kind='project';name=$name;destination=$destination;project=$project;script=(Get-AgentContainedPath $skill.pluginRoot $setup.script);metadataPath=$metadataPath;metadataHash=(Get-AgentHash $metadataPath);excludePath=$projectExclude;excludeHash=if($projectExclude){Get-AgentHash $projectExclude}else{$null};packageManifestHash=(Get-AgentHash (Join-Path $project 'Packages/manifest.json'));installPipeline=[bool]$Request.installUnityPipeline;replacePipeline=[bool]$Request.replaceUnityPipeline;pipelineVersion=[string]$Request.unityPipelineVersion;files=$files})
        }
    }
    if (($Request.installUnityCli -or $Request.installUnityPipeline -or $Request.unityPipelineVersion) -and -not $Request.setupProject) { throw 'Unity diagnostics options require live project setup.' }
    if($Request.setupProject -and -not @($ops | Where-Object kind -eq project).Count){throw 'The selected skills do not support project setup.'}
    if($Request.unityPipelineVersion -and -not $Request.installUnityPipeline){throw 'Pipeline version requires Pipeline installation.'}
    if ($Request.replaceUnityCli -and -not $Request.installUnityCli) { throw 'CLI replacement requires CLI installation.' }
    if ($Request.replaceUnityPipeline -and -not $Request.installUnityPipeline) { throw 'Pipeline replacement requires Pipeline installation.' }
    $sourceFiles=@()
    foreach ($dir in @('scripts','plugins','.agents/plugins')) {
        $sourceFiles += @(Get-ChildItem -LiteralPath (Join-Path $root $dir) -File -Recurse -Force | Sort-Object FullName | ForEach-Object { Assert-AgentPlainPath $_.FullName; [ordered]@{path=$_.FullName;hash=(Get-AgentHash $_.FullName)} })
    }
    $warnings=[Collections.Generic.List[string]]::new()
    if ($Request.setupProject) { $warnings.Add('Unity project writes can trigger imports and recompilation. Keep this project available exclusively to this installer until the operation finishes.') }
    if ($Request.installUnityPipeline) { $warnings.Add('Pipeline installation may modify Packages/manifest.json and its lockfile and download packages. Optional package failures do not roll back the exporter.') }
    if ('Codex' -in $Request.providers -and $Request.codexRoute -eq 'marketplace') {
        foreach($name in $Request.skills){
            $portable=Join-Path (Get-AgentSkillsRoot Codex User $null) $name
            if(Test-Path -LiteralPath $portable){$warnings.Add("A portable Codex skill also exists at $portable. Installing a marketplace plugin may expose duplicate skills.")}
        }
    }
    $plan=[ordered]@{operations=@($ops.ToArray());warnings=@($warnings.ToArray());sourceRoot=$root}
    $token=Hash-Text (($plan | ConvertTo-Json -Depth 40 -Compress) + ($sourceFiles | ConvertTo-Json -Depth 10 -Compress) + ($Request | Select-Object scope,repoRoot,unityCliPath | ConvertTo-Json -Compress))
    $plan.planId=$token
    $plan
}
function Backup-Operation($Operation, [string]$BackupRoot) {
    $paths=@($Operation.files | Where-Object { $_.state -ne 'same' -and $_.targetHash -and $_.targetHash -ne 'directory' } | ForEach-Object path)
    if ($Operation.metadataPath -and (Test-Path -LiteralPath $Operation.metadataPath -PathType Leaf)) { $paths += $Operation.metadataPath }
    if ($Operation.excludePath -and (Test-Path -LiteralPath $Operation.excludePath -PathType Leaf)) { $paths += $Operation.excludePath }
    if($Operation.kind -eq 'project') { foreach($name in @('manifest.json','packages-lock.json')) { $paths += Join-Path $Operation.project "Packages/$name" } }
    foreach($path in @($paths | Sort-Object -Unique)) {
        if(-not(Test-Path -LiteralPath $path -PathType Leaf)){continue}
        Assert-AgentPlainPath $path
        $saved=Join-Path $BackupRoot ((Hash-Text $path) + '.bak')
        if(Test-Path -LiteralPath $saved){continue}
        Copy-Item -LiteralPath $path -Destination $saved
        Add-Content -LiteralPath (Join-Path $BackupRoot 'files.ndjson') -Value (@{original=$path;backup=$saved;sha256=(Get-AgentHash $saved)} | ConvertTo-Json -Compress)
    }
}
function Get-Verification($Operation) {
    if($Operation.kind -eq 'marketplace'){
        $state=Get-CodexState
        $installed=@($state.installed | Where-Object { $_.name -eq $Operation.plugin -and $_.marketplaceName -eq $Operation.marketplace -and $_.version -eq $Operation.version -and $_.enabled })
        if(-not $state.available -or $installed.Count -ne 1){return @{status='warning';message='Codex did not report the expected enabled plugin version. Inspect the diagnostic log and retry.'}}
    }
    if ($Operation.kind -eq 'project') {
        $client=Join-Path (Split-Path $Operation.script) 'invoke-agent-context.ps1'
        $run=Invoke-Child $client @{Operation='editorStatus';UnityProjectRoot=$Operation.project;TimeoutSeconds=5} @() 15
        if($run.exitCode -ne 0){return @{status='activationPending';message='Exporter installed. Open and focus Unity, resolve any dialogs, then select Verify setup.';details=$run.output+$run.error}}
        return @{status='ready';message='Unity exporter status verified.'}
    }
    if($Operation.kind -eq 'portable') {
        $metadata=Get-Content -Raw -LiteralPath $Operation.metadataPath | ConvertFrom-Json
        foreach($file in $metadata.managedFiles){if((Get-AgentHash (Get-AgentContainedPath $Operation.destination $file.path)) -ne $file.sha256){return @{status='warning';message='Installed files contain local modifications.'}}}
    }
    return @{status='ready';message='Installation verified.'}
}

try {
    $request=Get-Content -Raw -LiteralPath $RequestPath | ConvertFrom-Json -AsHashtable
    if($request.schemaVersion -ne 1){throw 'Unsupported installer request version.'}
    $catalog=@(Get-Catalog)
    if($Action -eq 'inspect') {
        $state=@()
        foreach($skill in $catalog){foreach($provider in @('Codex','Claude','Gemini','Copilot','Cursor','OpenCode','Agents')){
            $destination=Join-Path (Get-AgentSkillsRoot $provider User $null) $skill.name
            $metadata=Join-Path $destination '.agent-skill-installation.json'
            $version=$null;if(Test-Path -LiteralPath $metadata -PathType Leaf){$version=(Get-Content -Raw -LiteralPath $metadata | ConvertFrom-Json).pluginVersion}
            $state+=@{name=$skill.name;provider=$provider;destination=$destination;installedVersion=$version;exists=(Test-Path -LiteralPath $destination)}
        }}
        Emit result @{status='ready';catalog=$catalog;installations=$state;codex=(Get-CodexState)};exit 0
    }
    $plan=New-Plan $request $catalog
    if($Action -eq 'plan'){Emit result $plan;exit 0}
    if($Action -eq 'verify'){
        $results=@();foreach($op in $plan.operations){if($op.kind -in @('portable','project','marketplace')){try{$results+=@{operation=$op.name;destination=$op.destination;verification=(Get-Verification $op)}}catch{$results+=@{operation=$op.name;verification=@{status='warning';message=$_.Exception.Message}}}}}
        Emit result @{status='verified';operations=$results};exit 0
    }
    if($request.planId -ne $plan.planId){throw 'Files, selections, or marketplace state changed after review. Generate a new plan.'}
    $approvedPaths=@($request.replaceFiles | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath([string]$_) })
    foreach($op in $plan.operations){
        foreach($file in $op.files){
            if($file.state -eq 'blocked'){throw "Destination is a directory: $($file.path)"}
            if($file.state -eq 'conflict' -and $file.path -notin $approvedPaths){throw "Customized file requires explicit replacement approval: $($file.path)"}
        }
        if($op.kind -eq 'marketplace' -and $op.collision -and -not $request.replaceMarketplace){throw "Marketplace '$($op.marketplace)' already points to $($op.previousRoot). Explicit replacement approval is required."}
    }
    $localRoot=if($env:AGENT_SKILLS_INSTALLER_DATA_ROOT){[IO.Path]::GetFullPath($env:AGENT_SKILLS_INSTALLER_DATA_ROOT)}else{Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'AgentSkillsInstaller'}
    Assert-AgentPlainPath $localRoot
    New-Item -ItemType Directory -Path $localRoot -Force | Out-Null
    $lock=$null
    try {
        $lock=[IO.File]::Open((Join-Path $localRoot 'installation.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        # Recheck after acquiring the lock; another wizard may have completed while we waited.
        if((New-Plan $request $catalog).planId -ne $plan.planId){throw 'Installation state changed. Review a fresh plan.'}
        $backup=Join-Path $localRoot ('backups/' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $backup -Force | Out-Null
        $plan | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath (Join-Path $backup 'plan.json') -Encoding utf8NoBOM
        foreach($op in $plan.operations){
            if($request.cancelPath -and (Test-Path -LiteralPath $request.cancelPath)){Emit result @{status='cancelled';completed=@($completed.ToArray());backupRoot=$backup};exit 0}
            Emit progress @{name=$op.name;kind=$op.kind;destination=$op.destination;status='running'}
            $activeOperation=$op
            foreach($file in $op.files){
                Assert-AgentPlainPath $file.path
                if((Get-AgentHash $file.path) -ne $file.targetHash -or ($file.source -and (Get-AgentHash $file.source) -ne $file.sourceHash)){throw "File changed before its operation began: $($file.path). Review a fresh plan."}
            }
            Backup-Operation $op $backup
            $run=$null
            if($op.kind -eq 'portable') {
                $parameters=@{Name=$op.name;Provider=$op.provider;Scope=$request.scope;Force=$true}
                if($request.scope -eq 'Workspace'){$parameters.RepoRoot=$request.repoRoot}
                $run=Invoke-Child (Join-Path $root 'scripts/install-agent-skill.ps1') $parameters @()
            } elseif($op.kind -eq 'project') {
                $parameters=@{UnityProjectRoot=$op.project;Force=$true;WaitForReadySeconds=10}
                if($op.installPipeline){$parameters.InstallUnityPipeline=$true}
                if($op.replacePipeline){$parameters.ReplaceUnityPipeline=$true}
                if($op.pipelineVersion){$parameters.UnityPipelineVersion=$op.pipelineVersion}
                if($request.unityCliPath){$parameters.UnityCliPath=$request.unityCliPath}
                $run=Invoke-Child $op.script $parameters @()
                if($run.exitCode -eq 0){foreach($file in @($op.files | Where-Object { -not $_.source -and $_.targetHash })) { Remove-Item -LiteralPath $file.path -Force }}
            } elseif($op.kind -eq 'unityCli') {
                $contract=Get-Content -Raw -LiteralPath $op.contract | ConvertFrom-Json
                if($op.path -and -not $op.replace){
                    Emit log @{message='Existing Unity CLI retained. Replacement was not approved.'}
                } else {
                    $temp=Join-Path ([IO.Path]::GetTempPath()) ('unity-installer-'+[guid]::NewGuid().ToString('N')+'.ps1')
                    try {
                        Invoke-WebRequest -Uri $contract.officialInstallerUrl -OutFile $temp
                        $run=Invoke-Child $temp $null @('-Target',$contract.requiredVersion,'-Channel',$contract.requiredChannel)
                        if($run.exitCode -eq 0){
                            $cli=Join-Path $env:LOCALAPPDATA 'Unity/bin/unity.exe'
                            $check=Invoke-Child $cli $null @('--version') 30
                            if($check.exitCode -or $check.output.Trim() -ne $contract.requiredVersion){throw 'Unity CLI exact target version could not be verified.'}
                            $request.unityCliPath=$cli
                        }
                    } finally {Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}
                }
            } elseif($op.kind -eq 'marketplace') {
                if($op.collision){$run=Invoke-Child $op.codex $null @('plugin','marketplace','remove',$op.marketplace,'--json');if($run.exitCode){throw $run.error}}
                if(-not $op.registered -or $op.collision){$run=Invoke-Child $op.codex $null @('plugin','marketplace','add',$root,'--json');if($run.exitCode){throw $run.error}}
                $run=Invoke-Child $op.codex $null @('plugin','add',"$($op.plugin)@$($op.marketplace)",'--json')
            }
            if($run){Emit log @{name=$op.name;message=($run.output+$run.error)};if($run.exitCode){throw "Installation failed ($($run.exitCode)): $($op.name). See the diagnostic log."}}
            $verification=Get-Verification $op
            if($op.kind -eq 'project'){
                $metadata=Get-Content -Raw -LiteralPath $op.metadataPath | ConvertFrom-Json
                if($metadata.pipeline -and $metadata.pipeline.state -in @('failed','unavailable','unsupported')){$verification=@{status='warning';message='Core exporter installed; optional Pipeline setup needs attention.';details=$metadata.pipeline}}
            }
            $result=@{name=$op.name;kind=$op.kind;destination=$op.destination;verification=$verification}
            $completed.Add($result);Emit progress $result
            $activeOperation=$null
            Add-Content -LiteralPath (Join-Path $backup 'completed.ndjson') -Value ($result | ConvertTo-Json -Depth 20 -Compress)
        }
        Emit result @{status='completed';completed=@($completed.ToArray());backupRoot=$backup;message='Start a new agent session to load installed skills.'}
    } finally {if($lock){$lock.Dispose()}}
} catch {
    Emit result @{status='failed';message=$_.Exception.Message;completed=@($completed.ToArray());failedOperation=$activeOperation;backupRoot=$backup}
    exit 1
}
