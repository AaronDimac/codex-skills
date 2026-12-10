#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$repo = Split-Path $PSScriptRoot
$skill = Join-Path $repo 'plugins/unity-scene-context/skills/unity-scene-context'
$canonical = Join-Path $skill 'scripts/install-project.ps1'
$wrapper = Join-Path $repo 'plugins/unity-scene-context/scripts/install-project.ps1'
$portable = Join-Path $repo 'scripts/install-agent-skill.ps1'
$shell = Get-AgentPowerShellPath
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('pipeline installer ' + [guid]::NewGuid().ToString('N'))
$assertions = 0
function Check($Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
function New-Project([string]$Name, [string]$Dependency, [string]$EditorVersion='6000.0.60f1') {
    $path = Join-Path $fixture $Name
    New-Item -ItemType Directory -Path "$path/Assets", "$path/Packages", "$path/ProjectSettings" -Force | Out-Null
    $dependencies = [ordered]@{ 'com.unity.other'='1.0.0' }
    if ($Dependency) { $dependencies['com.unity.pipeline'] = $Dependency }
    @{ dependencies=$dependencies } | ConvertTo-Json | Set-Content -LiteralPath "$path/Packages/manifest.json"
    "m_EditorVersion: $EditorVersion" | Set-Content -LiteralPath "$path/ProjectSettings/ProjectVersion.txt"
    return $path
}
function Read-Metadata([string]$Project) { Get-Content -Raw -LiteralPath "$Project/Library/AgentContext/.agent-project-installation.json" | ConvertFrom-Json }
function Get-Calls { if (Test-Path $env:PIPELINE_FIXTURE_LOG) { @(Get-Content $env:PIPELINE_FIXTURE_LOG) } }
function Clear-Calls { [IO.File]::WriteAllText($env:PIPELINE_FIXTURE_LOG, '') }
function Run-Project([string]$Project, [string[]]$Options=@(), [string]$Installer=$canonical) {
    $cliOption = if ('-UnityCliPath' -in $Options) { @() } else { @('-UnityCliPath', $fake) }
    $output = & $shell -NoProfile -File $Installer -UnityProjectRoot $Project -WaitForReadySeconds 1 @cliOption @Options 2>&1
    Check ($LASTEXITCODE -eq 0) "Project installer failed: $output"
    return ($output | Out-String)
}
$savedEnvironment = @{}
foreach ($key in @('PIPELINE_FIXTURE_LOG', 'PIPELINE_FIXTURE_MODE', 'PIPELINE_FIXTURE_VERSION', 'PIPELINE_FIXTURE_PID')) { $savedEnvironment[$key] = [Environment]::GetEnvironmentVariable($key) }
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $source = @'
using System;
using System.IO;
using System.Text.RegularExpressions;
using System.Diagnostics;
using System.Threading;
class PipelineFixture {
 static int Main(string[] args) {
  File.AppendAllText(Environment.GetEnvironmentVariable("PIPELINE_FIXTURE_LOG"), String.Join("|", args) + Environment.NewLine);
  string mode = Environment.GetEnvironmentVariable("PIPELINE_FIXTURE_MODE") ?? "success";
  if (args.Length == 1 && args[0] == "--version") { Console.Write(Environment.GetEnvironmentVariable("PIPELINE_FIXTURE_VERSION") ?? "1.0.0-beta.13"); return 0; }
  if (Array.IndexOf(args, "--help") >= 0) {
   if (mode == "missingHelp") { Console.Write("Usage: unity pipeline install [options]\n--project-path <path>\n"); return 0; }
   if (mode == "stable" || mode == "unsupportedEditor") {
    Console.Write("Usage: unity pipeline install [options]\n--project-path <path> --force --version <version> --format <format> --non-interactive\n  --no-skill  Skip companion skill setup\n"); return 0;
   }
   Console.Write("Usage: unity pipeline install [options]\n--project-path <path> --force --package-version <version> --format <format> --non-interactive\n"); return 0;
  }
  if (mode == "timeout" || mode == "overflow") {
   File.WriteAllText(Environment.GetEnvironmentVariable("PIPELINE_FIXTURE_PID"), Process.GetCurrentProcess().Id.ToString());
   if (mode == "overflow") { Console.Write(new string('x', 1100000)); Console.Out.Flush(); }
   Thread.Sleep(30000); return 0;
  }
  if (mode == "fail") { Console.Write("{\"success\":false,\"errors\":[{\"code\":\"NETWORK_ERROR\"}]}"); return 7; }
  if (mode == "unsupportedEditor") { Console.Write("{\"success\":false,\"errors\":[{\"code\":\"PIPELINE_EDITOR_UNSUPPORTED\"}]}"); return 6; }
  if (mode == "badjson") { Console.Write("not JSON"); return 0; }
  if (mode == "contradictory") { Console.Write("{\"success\":true,\"errors\":[{\"code\":\"ERROR\"}]}"); return 0; }
  if (mode == "missingSuccess") { Console.Write("{\"data\":{}}"); return 0; }
  if (mode == "nochange") { Console.Write("{\"success\":true}"); return 0; }
  string path = args[Array.IndexOf(args, "--project-path") + 1];
  int versionIndex = Array.IndexOf(args, mode == "stable" ? "--version" : "--package-version");
  string version = versionIndex >= 0 ? args[versionIndex + 1] : "0.9.0-exp.1";
  string manifest = Path.Combine(path, "Packages", "manifest.json");
  string text = File.ReadAllText(manifest);
  string dependency = "\"com.unity.pipeline\": \"" + version + "\"";
  if (text.Contains("\"com.unity.pipeline\"")) text = Regex.Replace(text, "\"com.unity.pipeline\"\\s*:\\s*\"[^\"]*\"", dependency);
  else text = Regex.Replace(text, "\"dependencies\"\\s*:\\s*\\{", "\"dependencies\": {" + dependency + ",");
  File.WriteAllText(manifest, text);
  Console.Write("{\"success\":true,\"errors\":[]}"); return 0;
 }
}
'@
    $fake = Join-Path $fixture 'unity fixture.exe'
    New-FixtureExecutable -Source $source -OutputPath $fake
    $env:PIPELINE_FIXTURE_LOG = Join-Path $fixture 'calls.log'
    $env:PIPELINE_FIXTURE_PID = Join-Path $fixture 'pid.txt'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.13'
    $env:PIPELINE_FIXTURE_MODE = 'success'
    Clear-Calls
    $env:PIPELINE_FIXTURE_MODE = 'missingHelp'
    $project = New-Project 'missing install flags'
    Run-Project $project @('-InstallUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'failed' -and @((Get-Calls) | Where-Object { $_ -match '^pipeline\|install\|--project-path' }).Count -eq 0) 'Missing CLI flags prevent mutation and preserve core setup'
    $env:PIPELINE_FIXTURE_MODE = 'success'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.13'

    $env:PIPELINE_FIXTURE_VERSION = '1.1.0'
    $env:PIPELINE_FIXTURE_MODE = 'stable'
    $project = New-Project 'stable exact package'
    Run-Project $project @('-InstallUnityPipeline', '-UnityPipelineVersion', '1.0.1') | Out-Null
    Check ((Read-Metadata $project).pipeline.observedDependency -eq '1.0.1' -and @(Get-Calls)[-1] -match '\|--version\|1\.0\.1\|--no-skill$') 'Stable CLI installs an exact package without modifying agent skills'
    $env:PIPELINE_FIXTURE_MODE = 'unsupportedEditor'
    $project = New-Project 'unsupported stable editor'
    $before = (Get-FileHash "$project/Packages/manifest.json").Hash
    Run-Project $project @('-InstallUnityPipeline', '-UnityPipelineVersion', '1.0.1') | Out-Null
    $pipeline = (Read-Metadata $project).pipeline
    Check ($pipeline.state -eq 'failed' -and $pipeline.message -match '6000\.5\.3f1' -and (Get-FileHash "$project/Packages/manifest.json").Hash -eq $before) 'Vendor refusal keeps core installation and reports the required Editor patch'
    $env:PIPELINE_FIXTURE_MODE = 'success'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.13'

    Clear-Calls
    $project = New-Project 'opt out'
    $hash = (Get-FileHash "$project/Packages/manifest.json").Hash
    Run-Project $project | Out-Null
    Check (@(Get-Calls).Count -eq 0) 'Default project setup makes no CLI calls'
    Check ((Read-Metadata $project).pipeline.state -eq 'notRequested') 'Default installation records opt-out'
    Check ((Get-FileHash "$project/Packages/manifest.json").Hash -eq $hash) 'Opt-out preserves package manifest'

    $project = New-Project 'latest project with spaces'
    $output = Run-Project $project @('-InstallUnityPipeline')
    $metadata = Read-Metadata $project
    Check ($metadata.pipeline.state -eq 'installed' -and $metadata.pipeline.observedDependency -eq '0.9.0-exp.1') 'Missing package installs resolved latest'
    Check ($metadata.pipeline.activation -eq 'notVerified' -and $output -match 'activation pending') 'No Editor leaves activation unverified and core setup successful'
    $calls = @(Get-Calls)
    Check (@($calls | Where-Object { $_ -match '^pipeline\|install\|--project-path\|' }).Count -eq 1) 'Installation is invoked once'
    $canonicalProject = ConvertTo-AgentFullPath $project
    Check ($calls[-1] -like "*--project-path|$canonicalProject|--format|json|--non-interactive*") 'Explicit spaced project path and noninteractive JSON are preserved'
    $manifest = Get-Content -Raw "$project/Packages/manifest.json" | ConvertFrom-Json
    Check ($manifest.dependencies.'com.unity.other' -eq '1.0.0') 'Unrelated dependency survives installation'
    Clear-Calls
    Run-Project $project @('-InstallUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'retained' -and @(Get-Calls).Count -eq 0) 'Repeated installation retains existing dependency without CLI calls'

    foreach ($dependency in @('0.1.0-exp.1', 'https://example.invalid/pipeline.git#custom', 'file:../custom-pipeline')) {
        $project = New-Project ('retained ' + [guid]::NewGuid().ToString('N')) $dependency
        $before = (Get-FileHash "$project/Packages/manifest.json").Hash
        Run-Project $project @('-InstallUnityPipeline', '-UnityPipelineVersion', '0.8.0-exp.1', '-Force') | Out-Null
        Check ((Read-Metadata $project).pipeline.observedDependency -eq $dependency) 'Existing dependency retained even with a pin and Force'
        Check ((Get-FileHash "$project/Packages/manifest.json").Hash -eq $before -and @(Get-Calls).Count -eq 0) 'Retained dependency never contacts CLI or rewrites manifest'
    }
    $project = New-Project 'replace latest' 'file:../custom-pipeline'
    Run-Project $project @('-InstallUnityPipeline', '-ReplaceUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.observedDependency -eq '0.9.0-exp.1' -and @(Get-Calls)[-1] -match '\|--force$') 'Explicit replacement resolves latest with CLI force'
    Clear-Calls
    $project = New-Project 'replace pinned' '0.1.0-exp.1'
    Run-Project $project @('-InstallUnityPipeline', '-ReplaceUnityPipeline', '-UnityPipelineVersion', '0.8.0-exp.1') $wrapper | Out-Null
    Check ((Read-Metadata $project).pipeline.observedDependency -eq '0.8.0-exp.1' -and @(Get-Calls)[-1] -match '\|--package-version\|0\.8\.0-exp\.1$') 'Compatibility wrapper forwards explicit pin, replacement and CLI path'

    Clear-Calls
    $project = New-Project 'dry run'
    $hash = (Get-FileHash "$project/Packages/manifest.json").Hash
    $output = Run-Project $project @('-InstallUnityPipeline', '-WhatIf')
    Check ($output -match 'What if:.*com.unity.pipeline' -and @(Get-Calls).Count -eq 0) 'WhatIf previews Pipeline with no CLI or network calls'
    Check (-not (Test-Path "$project/Library") -and -not (Test-Path "$project/Assets/Editor") -and (Get-FileHash "$project/Packages/manifest.json").Hash -eq $hash) 'WhatIf creates no exporter, metadata or package changes'

    foreach ($mode in @('fail', 'badjson', 'contradictory', 'missingSuccess', 'nochange')) {
        Clear-Calls
        $env:PIPELINE_FIXTURE_MODE = $mode
        $project = New-Project "failure $mode"
        $output = Run-Project $project @('-InstallUnityPipeline')
        Check ((Read-Metadata $project).pipeline.state -eq 'failed' -and (Test-Path "$project/Assets/Editor/AgentContext/AgentSceneSnapshotExporter.cs")) "$mode failure preserves installed exporter"
        Check ($output -match 'Core installation continues' -and @((Get-Calls) | Where-Object { $_ -match '^pipeline\|install\|--project-path' }).Count -eq 1) "$mode failure warns and never retries"
    }
    $env:PIPELINE_FIXTURE_MODE = 'success'
    foreach ($version in @('1.0.0-beta.9', '1.0.0')) {
        $env:PIPELINE_FIXTURE_VERSION = $version
        $project = New-Project "compatible $version"
        Run-Project $project @('-InstallUnityPipeline') | Out-Null
        Check ((Read-Metadata $project).pipeline.state -eq 'installed') 'Tested older and probe-eligible newer CLI versions can install with verified help'
    }
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.8'
    $project = New-Project 'unsupported CLI'
    Run-Project $project @('-InstallUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'failed') 'Unsupported CLI leaves optional install failed and core usable'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.13'
    $project = New-Project 'missing CLI'
    Run-Project $project @('-InstallUnityPipeline', '-UnityCliPath', (Join-Path $fixture 'missing.exe')) | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'failed') 'Explicit unavailable CLI warns and preserves core installation'
    Clear-Calls
    $project = New-Project 'Unity 2022' '' '2022.3.60f1'
    Run-Project $project @('-InstallUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'failed' -and @(Get-Calls).Count -eq 0) 'Unity older than 6 skips optional installation'
    $project = New-Project 'bad manifest'
    'malformed' | Set-Content "$project/Packages/manifest.json"
    Run-Project $project @('-InstallUnityPipeline') | Out-Null
    Check ((Read-Metadata $project).pipeline.state -eq 'failed' -and (Get-Content -Raw "$project/Packages/manifest.json").Trim() -eq 'malformed') 'Malformed manifest is preserved and does not prevent exporter installation'

    foreach ($options in @(@('-ReplaceUnityPipeline'), @('-UnityPipelineVersion', '0.8.0-exp.1'), @('-InstallUnityPipeline', '-UnityPipelineVersion', 'latest'))) {
        $project = New-Project ('invalid ' + [guid]::NewGuid().ToString('N'))
        & $shell -NoProfile -File $canonical -UnityProjectRoot $project @options 2>&1 | Out-Null
        Check ($LASTEXITCODE -ne 0 -and -not (Test-Path "$project/Assets/Editor")) 'Invalid options reject before any installation'
    }

    # Portable setup must install Pipeline once per project, not once per provider.
    Clear-Calls
    $workspace = Join-Path $fixture 'portable workspace'
    New-Item -ItemType Directory -Path $workspace | Out-Null
    $project = New-Project 'portable project'
    & $shell -NoProfile -File $portable -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $workspace -SetupProject -UnityProjectRoot $project -WaitForReadySeconds 1 -UnityCliPath $fake -InstallUnityPipeline 2>&1 | Out-Null
    Check ($LASTEXITCODE -eq 0 -and (Read-Metadata $project).pipeline.state -eq 'installed') 'Portable installer forwards optional project installation'
    Check (@((Get-Calls) | Where-Object { $_ -match '^pipeline\|install\|--project-path' }).Count -eq 1) 'All-provider install performs package installation exactly once'
    $installed = Join-Path $workspace '.agents/skills/unity-scene-context'
    Check (Test-Path "$installed/scripts/unity-pipeline-install.psm1") 'Shared package installer ships in portable payload'
    Clear-Calls
    Run-Project $project @('-InstallUnityPipeline') (Join-Path $installed 'scripts/install-project.ps1') | Out-Null
    Check (@(Get-Calls).Count -eq 0) 'Installed canonical copy is self-contained and retains existing package'
    Add-Content "$installed/SKILL.md" 'local customization'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.9'
    $cliReplacement = @(if ($IsWindows) { '-InstallUnityCli'; '-ReplaceUnityCli' })
    & $shell -NoProfile -File $portable -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $workspace -SetupProject -UnityProjectRoot $project -WaitForReadySeconds 1 -UnityCliPath $fake @cliReplacement -InstallUnityPipeline -ReplaceUnityPipeline 2>&1 | Out-Null
    Check ($LASTEXITCODE -ne 0 -and @((Get-Calls) | Where-Object { $_ -match '^pipeline\|' }).Count -eq 0) 'Customization preflight precedes external installation'
    $env:PIPELINE_FIXTURE_VERSION = '1.0.0-beta.13'

    Clear-Calls
    $previewWorkspace = Join-Path $fixture 'portable preview workspace'
    New-Item -ItemType Directory -Path $previewWorkspace | Out-Null
    $previewProject = New-Project 'portable preview project'
    $before = (Get-FileHash "$previewProject/Packages/manifest.json").Hash
    $cliInstall = @(if ($IsWindows) { '-InstallUnityCli' })
    $preview = & $shell -NoProfile -File $portable -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $previewWorkspace -SetupProject -UnityProjectRoot $previewProject -UnityCliPath $fake @cliInstall -InstallUnityPipeline -WhatIf 2>&1
    Check ($LASTEXITCODE -eq 0 -and ($preview | Out-String) -match 'What if:.*com.unity.pipeline') "Portable WhatIf exposes the package action: $preview"
    Check (-not (Test-Path "$previewWorkspace/.agents") -and -not (Test-Path "$previewProject/Library") -and (Get-FileHash "$previewProject/Packages/manifest.json").Hash -eq $before) 'Combined WhatIf makes no skill, metadata or package writes'
    Check (@((Get-Calls) | Where-Object { $_ -ne '--version' }).Count -eq 0) 'Combined WhatIf only performs local CLI version detection'
    Clear-Calls
    & $shell -NoProfile -File $portable -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $previewWorkspace -InstallUnityPipeline 2>&1 | Out-Null
    Check ($LASTEXITCODE -ne 0 -and @(Get-Calls).Count -eq 0 -and -not (Test-Path "$previewWorkspace/.agents")) 'Portable Pipeline option requires SetupProject before any work'

    # Use a copied, isolated contract to shorten the process budget; production remains 120 seconds.
    $sandbox = Join-Path $fixture 'bounded helper'
    New-Item -ItemType Directory -Path "$sandbox/scripts", "$sandbox/references" | Out-Null
    Copy-Item "$skill/scripts/agent-platform.psm1", "$skill/scripts/unity-pipeline-install.psm1", "$skill/scripts/unity-cli-support.psm1" "$sandbox/scripts"
    $contract = Get-Content -Raw "$skill/references/unity-cli-dependency.json" | ConvertFrom-Json
    Check ($contract.pipelineInstallation.timeoutMilliseconds -eq 120000) 'Production install deadline is 120 seconds'
    $contract.pipelineInstallation.timeoutMilliseconds = 300
    $contract | ConvertTo-Json -Depth 20 | Set-Content "$sandbox/references/unity-cli-dependency.json"
    Import-Module "$sandbox/scripts/unity-pipeline-install.psm1" -Force -DisableNameChecking
    foreach ($mode in @('timeout', 'overflow')) {
        $env:PIPELINE_FIXTURE_MODE = $mode
        $project = New-Project "bounded $mode"
        $result = Invoke-ScenePipelineInstall -Project $project -InstallUnityPipeline -UnityCliPath $fake -WarningAction SilentlyContinue
        Check ($result.state -eq 'failed' -and $result.message -match 'deadline|byte budget') "$mode is bounded and reported"
        $launchedPid = [int](Get-Content $env:PIPELINE_FIXTURE_PID)
        Check (-not (Get-Process -Id $launchedPid -ErrorAction SilentlyContinue)) "$mode cleans up the launched process"
    }
    # Cancel during a real pending CLI process, rather than merely testing a timeout path.
    $env:PIPELINE_FIXTURE_MODE = 'timeout'
    Remove-Item -LiteralPath $env:PIPELINE_FIXTURE_PID
    $project = New-Project 'interrupted install'
    $job = Start-ThreadJob -ScriptBlock {
        param($Module, $Project, $Cli)
        Import-Module $Module -Force -DisableNameChecking
        Invoke-ScenePipelineInstall -Project $Project -InstallUnityPipeline -UnityCliPath $Cli
    } -ArgumentList "$skill/scripts/unity-pipeline-install.psm1", $project, $fake
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while (-not (Test-Path $env:PIPELINE_FIXTURE_PID) -and [DateTime]::UtcNow -lt $deadline -and $job.State -in @('Running', 'NotStarted')) { Start-Sleep -Milliseconds 25 }
        Check (Test-Path $env:PIPELINE_FIXTURE_PID) "Interrupted install launched its process: $(Receive-Job $job | Out-String)"
        $launchedPid = [int](Get-Content $env:PIPELINE_FIXTURE_PID)
        Stop-Job $job
        Check (-not (Get-Process -Id $launchedPid -ErrorAction SilentlyContinue)) 'Interruption cleans up the launched CLI immediately'
    } finally { Stop-Job $job; Remove-Job $job -Force }
    Write-Host "Pipeline installer tests passed ($assertions assertions)."
} finally {
    foreach ($key in $savedEnvironment.Keys) { [Environment]::SetEnvironmentVariable($key, $savedEnvironment[$key]) }
    $full = [IO.Path]::GetFullPath($fixture)
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($full.StartsWith($temp, (Get-AgentPathComparison))) { Remove-Item -LiteralPath $full -Recurse -Force }
}
