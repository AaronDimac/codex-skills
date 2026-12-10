#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$scripts=Join-Path $root 'plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $scripts 'unity-project-discovery.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $scripts 'unity-setup.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('wizard-setup-'+[guid]::NewGuid().ToString('N'))
$saved=@{}
foreach($key in @('AGENT_SKILLS_INSTALLER_DATA_ROOT','LOCALAPPDATA','PATH','WIZARD_VERSION','WIZARD_CALLS','WIZARD_MODE','WIZARD_VENDOR_FIXTURE','UNITY_CLI_CHANNEL','UNITY_CLI_SKIP_SETUP')){$saved[$key]=[Environment]::GetEnvironmentVariable($key)}
$assertions=0
function Check($Value,[string]$Message){$script:assertions++;if(-not $Value){throw $Message}}
function New-Project([string]$Path,[string]$Version='6000.0.67f1',[string]$Dependency) {
    New-Item -ItemType Directory -Path "$Path/Assets","$Path/Packages","$Path/ProjectSettings" -Force | Out-Null
    [IO.File]::WriteAllText("$Path/ProjectSettings/ProjectVersion.txt","m_EditorVersion: $Version")
    $dependencies=@{};if($Dependency){$dependencies['com.unity.pipeline']=$Dependency}
    @{dependencies=$dependencies} | ConvertTo-Json | Set-Content -LiteralPath "$Path/Packages/manifest.json"
}
function Backend([string]$Action,$Request) {
    $path=Join-Path $fixture 'request.json';$Request | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $path
    $records=@(& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File "$root/scripts/invoke-skill-installer.ps1" -Action $Action -RequestPath $path | ForEach-Object {$_ | ConvertFrom-Json})
    $result=@($records | Where-Object type -eq result)
    Check ($result.Count -eq 1) 'Backend must emit one final result.'
    $result[0].data
}
try {
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $repo=Join-Path $fixture 'repository with café'
    New-Project $repo
    $scan=Find-SceneRepositoryProjects $repo
    Check ($scan.complete -and $scan.candidates.Count -eq 1 -and $scan.candidates[0].path -eq $repo) 'Discover a root project.'
    New-Project "$repo/nested/ignored"
    New-Item -ItemType Directory -Path "$repo/.utmp/RelWithDebInfo/native/arm64/.cmake/deep/generated/files","$repo/other/deep/generated/tree/with/more/directories" -Force | Out-Null
    $scan=Find-SceneRepositoryProjects $repo
    Check ($scan.complete -and $scan.candidates.Count -eq 1 -and $scan.issues.Count -eq 0 -and $scan.visitedDirectories -eq 1) 'Confirmed projects are search boundaries, including deeply generated files and nested project copies.'
    $container=Join-Path $fixture 'multi-project repository'
    New-Project "$container/games/first"
    New-Project "$container/games/second"
    New-Item -ItemType Directory -Path "$container/games/first/.utmp/native/build/deep/generated/tree/with/more/directories" -Force | Out-Null
    $scan=Find-SceneRepositoryProjects $container
    Check ($scan.complete -and $scan.candidates.Count -eq 2 -and $scan.issues.Count -eq 0) 'Continue through sibling projects without searching their generated files.'
    $scan=Find-SceneRepositoryProjects "$container/games"
    Check ($scan.complete -and $scan.candidates.Count -eq 2) 'Discover sibling projects in a common folder.'
    $scan=Find-SceneRepositoryProjects "$container/games/first"
    Check ($scan.complete -and $scan.candidates.Count -eq 1) 'Find nested project without searching ancestors.'
    New-Project "$container/Library/ignored"
    New-Project "$container/.utmp/generated/ignored"
    $scan=Find-SceneRepositoryProjects $container
    Check ($scan.complete -and $scan.candidates.Count -eq 2) 'Skip Library and .utmp outside confirmed projects too.'
    $nestedRepo=Join-Path $fixture 'nested-repo'
    $nestedProject=Join-Path $nestedRepo 'a/b/c/d/e/f/g/game'
    New-Project $nestedProject
    $venv=Join-Path $nestedRepo 'scripts/voice-environment'
    New-Project "$venv/Lib/site-packages/ignored-project"
    Set-Content -LiteralPath (Join-Path $venv 'pyvenv.cfg') -Value 'version = 3.12'
    $scan=Find-SceneRepositoryProjects $nestedRepo -DirectoryBudget 10
    Check ($scan.complete -and $scan.candidates.Count -eq 1 -and $scan.candidates[0].path -eq [IO.Path]::GetFullPath($nestedProject)) 'Find a deep project within the budget without following Python virtual environments.'
    Check (-not (Find-SceneRepositoryProjects $container -SearchDepth 0).complete) 'Depth limits must not imply uniqueness.'
    Check (-not (Find-SceneRepositoryProjects $container -DirectoryBudget 1).complete) 'Directory budget must not imply uniqueness.'
    $stop=Join-Path $fixture 'cancel';[IO.File]::WriteAllText($stop,'stop')
    Check (-not (Find-SceneRepositoryProjects $repo -CancelPath $stop).complete) 'Stop discovery at a safe boundary.'
    $invalid=$false;try{Find-SceneRepositoryProjects "$fixture/missing" | Out-Null}catch{$invalid=$true};Check $invalid 'Reject invalid roots.'
    $bad=Join-Path $fixture 'malformed';New-Project $bad
    '{broken' | Set-Content "$bad/Packages/manifest.json"
    $scan=Find-SceneRepositoryProjects $bad
    Check ($scan.candidates.Count -eq 0 -and $scan.issues.Count -gt 0) 'Report malformed Unity candidates.'

    $env:AGENT_SKILLS_INSTALLER_DATA_ROOT=Join-Path $fixture 'data'
    $env:LOCALAPPDATA=Join-Path $fixture 'local'
    $env:WIZARD_CALLS=Join-Path $fixture 'calls.txt'
    $env:WIZARD_VERSION='1.2.0'
    $cliFolder=Join-Path $env:LOCALAPPDATA 'Unity/bin';New-Item -ItemType Directory -Path $cliFolder -Force | Out-Null
    $cli=Join-Path $cliFolder 'unity.exe'
    $source=@'
using System;
using System.IO;
using System.Text.Json.Nodes;
class FakeCli {
 static int Main(string[] args) {
  File.AppendAllText(Environment.GetEnvironmentVariable("WIZARD_CALLS"),string.Join("|",args)+"\n");
  if(Environment.GetEnvironmentVariable("WIZARD_MODE")=="fail")return 9;
  if(args.Length==1 && args[0]=="--version"){
   string versionFile=Path.Combine(AppContext.BaseDirectory,"fixture-version.txt");
   Console.Write(File.Exists(versionFile)?File.ReadAllText(versionFile):Environment.GetEnvironmentVariable("WIZARD_VERSION"));return 0;
  }
  if(Array.IndexOf(args,"--help")>=0){
   if(Environment.GetEnvironmentVariable("WIZARD_MODE")=="badHelp"){Console.Write("incomplete help");return 0;}
   string command= args[0]=="vcs" ? "vcs diff" : args[0]=="pipeline" ? "pipeline install" : args[0];
   Console.Write("Usage: unity "+command+" [options]\n--from --to --format --non-interactive --project-path --force --version\n  --no-skill\n");return 0;
  }
  if(args[0]=="pipeline"){
   string project=args[Array.IndexOf(args,"--project-path")+1];
   if(Array.IndexOf(args,"--no-skill")<0)return 8;
   string version=args[Array.IndexOf(args,"--version")+1];
   string path=Path.Combine(project,"Packages","manifest.json");
   var manifest=JsonNode.Parse(File.ReadAllText(path));manifest["dependencies"]["com.unity.pipeline"]=version;File.WriteAllText(path,manifest.ToJsonString());
   Console.Write("{\"success\":true,\"errors\":[]}");return 0;
  }
  Console.Write("{\"success\":false,\"data\":{\"instances\":[]},\"errors\":[]}");return 1;
 }
}
'@
    New-FixtureExecutable -Source $source -OutputPath $cli
    Check ((Get-SceneSetupCli -UnityCliPath $cli -CheckCommands).state -eq 'current') 'Current CLI requires successful command probes.'
    $env:WIZARD_VERSION='1.0.0-beta.9';Check ((Get-SceneSetupCli -UnityCliPath $cli).action -eq 'update') 'Older tested CLI should update in the wizard.'
    $env:WIZARD_VERSION='2.0.0-beta.1';Check ((Get-SceneSetupCli -UnityCliPath $cli -CheckCommands).action -eq 'replace') 'Switch newer prerelease CLI to the reviewed stable target.'
    $env:WIZARD_VERSION='invalid';Check ((Get-SceneSetupCli -UnityCliPath $cli).state -eq 'incompatible') 'Malformed versions are incompatible, not missing.'
    $env:WIZARD_MODE='fail';Check ((Get-SceneSetupCli -UnityCliPath $cli).state -eq 'undetectable') 'Failed probes must not be missing.'
    $env:WIZARD_MODE='';$env:WIZARD_VERSION='1.2.0'
    Check ((Get-SceneSetupCli -UnityCliPath "$fixture/not-an-executable").state -eq 'undetectable') 'Invalid explicit executable is not missing.'
    $pathBefore=$env:PATH;$localBefore=$env:LOCALAPPDATA
    try {
        $env:PATH=$fixture;$env:LOCALAPPDATA=Join-Path $fixture 'empty-local'
        Check ((Get-SceneSetupCli -IncludeStandardInstallation).state -eq 'missing') 'Missing means no executable was found, not a failed check.'
        $env:PATH="$cliFolder;$cliFolder/../duplicate";New-Item -ItemType Directory -Path "$cliFolder/../duplicate" | Out-Null
        Copy-Item -LiteralPath $cli -Destination "$cliFolder/../duplicate/unity.exe"
        Check ((Get-SceneSetupCli).state -eq 'undetectable') 'Multiple executables require selection, not installation.'
    } finally { $env:PATH=$pathBefore;$env:LOCALAPPDATA=$localBefore }
    $target='1.0.1'
    foreach($case in @(@('','missing','install'),@('0.7.0','outdated','update'),@($target,'current','keep'),@('1.1.0-exp.1','newer','replace'),@('9.0.0','newer','replace'),@('file:../custom','custom','replace'))) {
        New-Project $repo -Dependency $case[0]
        $state=Get-SceneSetupPipeline $repo
        Check ($state.state -eq $case[1] -and $state.action -eq $case[2]) "Pipeline policy: $($case[0])"
    }
    New-Project $repo -Version '2022.3.1f1';Check ((Get-SceneSetupPipeline $repo).state -eq 'incompatible') 'Older Unity needs core setup.'
    $request=@{schemaVersion=2;skills=@('unity-scene-context');providers=@('Agents');scope='Workspace';repoRoot=$repo;unityProjectRoot=$repo;codexRoute='portable';setupMode='recommended';unityCliPath=$cli}
    $request.setupProject=$request.manageUnityCli=$request.manageUnityPipeline=$true
    New-Project $repo -Dependency '1.1.0-exp.1'
    $env:WIZARD_VERSION='2.0.0-beta.1'
    foreach($mode in @('recommended','advanced')){
        $request.setupMode=$mode
        $plan=Backend plan $request
        $cliPlan=$plan.operations | Where-Object kind -eq unityCli
        $projectPlan=$plan.operations | Where-Object kind -eq project
        Check ($cliPlan.action -eq 'replace' -and $cliPlan.requiresApproval -and $cliPlan.version -eq '1.2.0') "$mode plans an approved switch from a newer CLI beta."
        Check ($projectPlan.pipeline.action -eq 'replace' -and $projectPlan.requiresApproval -and $projectPlan.replacePipeline -and $projectPlan.pipelineVersion -eq $target) "$mode plans an approved switch from a newer experimental package."
    }
    $request.planId=$plan.planId
    $result=Backend apply $request
    Check ($result.status -eq 'failed' -and $result.message -match 'approval' -and $result.completed.Count -eq 0) "Replacement approval is required before any operation. $($result.message)"
    New-Project $repo
    $request.Remove('unityCliPath')
    try {
        $env:LOCALAPPDATA=Join-Path $fixture 'empty-local'
        $env:PATH=$fixture
        $plan=Backend plan $request
        $cliPlan=$plan.operations | Where-Object kind -eq unityCli
        $projectPlan=$plan.operations | Where-Object kind -eq project
        Check ($cliPlan.action -eq 'install' -and $cliPlan.version -eq '1.2.0') "Advanced fresh CLI installation uses the stable pin. $($plan.message) $($cliPlan.message)"
        Check ($projectPlan.pipeline.action -eq 'install' -and $projectPlan.pipelineVersion -eq $target) 'Advanced fresh Pipeline installation uses the stable pin.'
    } finally { $env:LOCALAPPDATA=$localBefore;$env:PATH=$pathBefore }
    $request.unityCliPath=$cli
    $request.setupMode='recommended'
    New-Project $repo -Dependency '0.8.0-exp.1'
    $env:WIZARD_VERSION='1.0.0-beta.13'
    $plan=Backend plan $request
    $cliPlan=@($plan.operations | Where-Object kind -eq unityCli)[0]
    Check ($cliPlan.action -eq 'update' -and $cliPlan.installedVersion -eq '1.0.0-beta.13' -and $cliPlan.version -eq '1.2.0') 'Recommended Setup plans a stable CLI upgrade from beta.13.'
    $env:WIZARD_VERSION='1.2.0'
    $plan=Backend plan $request
    Check ($plan.schemaVersion -eq 2 -and @($plan.operations | Where-Object kind -eq unityCli).action -eq 'keep') "Plan current CLI: $($plan.message)"
    $request.planId=$plan.planId
    $result=Backend apply $request
    Check ($result.status -eq 'activationPending') "Closed Editor should be pending, not complete: $($result.message)"
    $manifest=Get-Content -Raw "$repo/Packages/manifest.json" | ConvertFrom-Json -AsHashtable
    Check ($manifest.dependencies['com.unity.pipeline'] -eq $target) 'Recommended Setup upgrades experimental Pipeline to the exact stable target.'
    $paths=@("$repo/Packages/manifest.json","$repo/Library/AgentContext/.agent-project-installation.json","$repo/.agents/skills/unity-scene-context/.agent-skill-installation.json","$repo/Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs")
    $before=@($paths | ForEach-Object {@{hash=(Get-FileHash $_).Hash;time=(Get-Item $_).LastWriteTimeUtc}})
    $plan=Backend plan $request;Check (@($plan.operations | Where-Object action -ne keep).Count -eq 0) 'Repeated setup must plan no installations.'
    $request.planId=$plan.planId;$result=Backend apply $request
    for($i=0;$i -lt $paths.Count;$i++){Check ((Get-FileHash $paths[$i]).Hash -eq $before[$i].hash -and (Get-Item $paths[$i]).LastWriteTimeUtc -eq $before[$i].time) 'Repeated setup must preserve bytes and modification times.'}
    Check (@(Get-Content $env:WIZARD_CALLS | Where-Object { $_ -like 'pipeline|install|*' -and $_ -notlike '*--help*' }).Count -eq 1) 'Repeated setup must not invoke Pipeline installation.'
    $plan=Backend plan $request;$request.planId=$plan.planId
    '{}' | Set-Content "$repo/Packages/packages-lock.json"
    $result=Backend apply $request;Check ($result.status -eq 'failed' -and $result.message -match 'changed') 'Reject lockfile changes after review.'
    Remove-Item -LiteralPath "$repo/Packages/packages-lock.json"
    $exporter=[IO.Path]::GetFullPath($paths[3])
    $originalExporter=[IO.File]::ReadAllBytes($exporter)
    Add-Content -LiteralPath $exporter -Value '// Local customization'
    $customHash=(Get-FileHash -LiteralPath $exporter).Hash
    $plan=Backend plan $request;$request.planId=$plan.planId
    $result=Backend apply $request
    Check ($result.status -eq 'failed' -and $result.message -match 'Back up and replace existing files' -and $result.message.Contains($exporter)) "A file conflict reports its path and the approval needed. $($result.message)"
    Check ((Get-FileHash -LiteralPath $exporter).Hash -eq $customHash) 'Declining overwrite approval preserves the local file.'
    [IO.File]::WriteAllBytes($exporter,$originalExporter)
    New-Project $repo -Dependency 'file:../custom'
    $request.setupMode='advanced';$request.setupProject=$true;$request.manageUnityCli=$true;$request.manageUnityPipeline=$true
    $plan=Backend plan $request
    Check (@($plan.operations | Where-Object kind -eq project).pipeline.action -eq 'replace') 'A managed custom source can switch to stable with review approval.'
    $request.planId=$plan.planId
    $result=Backend apply $request
    Check ($result.status -eq 'failed' -and $result.message -match 'approval') 'Custom package replacement requires specific approval.'
    $request.approveDependencies=@('project');$result=Backend apply $request
    Check ($result.status -eq 'activationPending') "Approved replacement uses the existing exact-version installation path: $($result.status) $($result.message)"
    $manifest=Get-Content -Raw "$repo/Packages/manifest.json" | ConvertFrom-Json -AsHashtable
    Check ($manifest.dependencies['com.unity.pipeline'] -eq $target) 'Replace custom source only with the reviewed target.'
    $request.Remove('approveDependencies')
    $env:WIZARD_MODE='badHelp';$request.repairUnityCli=$true
    $plan=Backend plan $request
    $cliPlan=@($plan.operations | Where-Object kind -eq unityCli)[0]
    Check ($cliPlan.repairAvailable -and $cliPlan.requiresApproval -and $cliPlan.action -eq 'replace') 'Only an identified unhealthy user-global CLI offers approved repair.'
    $request.planId=$plan.planId;$result=Backend apply $request
    Check ($result.status -eq 'failed' -and $result.message -match 'approval') 'Repair requires explicit approval before invoking the vendor installer.'
    $request.Remove('repairUnityCli');$env:WIZARD_MODE=''
    $request.manageUnityCli=$false
    $result=Backend plan $request;Check ($result.status -eq 'failed' -and $result.message -match 'requires') 'Reject Pipeline without its CLI dependency.'
    $request.manageUnityPipeline=$false
    $plan=Backend plan $request;$request.planId=$plan.planId;$request.cancelPath=$stop
    $result=Backend apply $request
    Check ($result.status -eq 'cancelled' -and $result.completed.Count -eq 0) 'Cancellation preserves completed work and prevents the next operation.'
    $request.Remove('cancelPath')
    $env:WIZARD_MODE='fail';$request.manageUnityCli=$true
    $plan=Backend plan $request;$request.planId=$plan.planId;$result=Backend apply $request
    Check ($result.status -eq 'failed' -and $result.completed.Count -eq 0) 'Uncertain CLI detection must block mutation before any work.'
    $env:WIZARD_MODE=''
    $request.unityProjectRoot=$fixture;$result=Backend plan $request;Check ($result.status -eq 'failed') 'Reject projects outside repository.'

    # Simulate vendor output without downloading or changing any real installation.
    $env:WIZARD_VENDOR_FIXTURE=Join-Path $fixture 'vendor.ps1'
    $env:WIZARD_VERSION='1.0.0-beta.13'
    $env:UNITY_CLI_CHANNEL='beta'
    $env:UNITY_CLI_SKIP_SETUP='0'
    @'
param([string]$Target, [ValidateSet('', 'alpha', 'beta')][string]$Channel = $env:UNITY_CLI_CHANNEL)
if ($Target -cne '1.2.0' -or $Channel -cne '' -or $env:UNITY_CLI_SKIP_SETUP -cne '1') { exit 8 }
[IO.File]::WriteAllText((Join-Path $env:LOCALAPPDATA 'Unity/bin/fixture-version.txt'), $Target)
Write-Output 'vendor progress'
'@ | Set-Content $env:WIZARD_VENDOR_FIXTURE
    $module=Get-Module unity-setup
    & $module { function script:Invoke-WebRequest { param($Uri,$OutFile) Copy-Item -LiteralPath $env:WIZARD_VENDOR_FIXTURE -Destination $OutFile } }
    & $module {
        $script:fixtureContract = Get-SceneCliContract
        $script:fixtureContract.officialInstallerSha256 = (Get-FileHash -LiteralPath $env:WIZARD_VENDOR_FIXTURE -Algorithm SHA256).Hash
        function script:Get-SceneCliContract { $script:fixtureContract }
    }
    Check ((Get-SceneSetupCli -UnityCliPath $cli).version -eq '1.0.0-beta.13') 'The vendor fixture starts with an installed beta.'
    $installed=@(Install-SceneSetupCli)
    Check ($installed.Count -eq 1 -and $installed[0] -eq $cli) 'Vendor stdout must not contaminate the returned executable path.'
    Check ((Get-SceneSetupCli -UnityCliPath $cli -CheckCommands).version -eq '1.2.0') 'Verify the stable CLI after the vendor fixture upgrades the beta.'
    Check ($env:UNITY_CLI_CHANNEL -ceq 'beta' -and $env:UNITY_CLI_SKIP_SETUP -ceq '0') 'Stable selection and skipped skill setup apply only to the vendor child.'
    Add-Content -LiteralPath $env:WIZARD_VENDOR_FIXTURE -Value 'exit 99'
    try {
        Install-SceneSetupCli | Out-Null
        throw 'Unexpected success after the vendor script changed.'
    } catch {
        Check ($_.Exception.Message -match 'SHA-256 verification failed') 'Reject a changed vendor script before launching it.'
    }
    Write-Host "Wizard setup tests passed ($assertions assertions)."
} finally {
    foreach($key in $saved.Keys){[Environment]::SetEnvironmentVariable($key,$saved[$key])}
    $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    if(-not $full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)){throw 'Fixture cleanup escaped the temporary directory.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
