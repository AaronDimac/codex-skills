#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$ErrorActionPreference='Stop'
$repositoryRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$installer=Join-Path $repositoryRoot 'scripts\install-agent-skill.ps1'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('unity-cli-installer-tests-'+[Guid]::NewGuid().ToString('N'))
$script:assertions=0
function Assert-True([bool]$Condition,[string]$Message){$script:assertions++;if(-not$Condition){throw "Assertion failed: $Message"}}
New-Item -ItemType Directory -Path $testRoot|Out-Null
try{
    $fakeSource=@'
using System;
using System.IO;
public static class FakeUnityVersion {
  public static int Main(string[] args) {
    File.AppendAllText(Environment.GetEnvironmentVariable("FAKE_UNITY_LOG"),String.Join(" ",args)+Environment.NewLine);
    Console.Write(Environment.GetEnvironmentVariable("FAKE_UNITY_VERSION"));return 0;
  }
}
'@
    $fakeCli=Join-Path $testRoot 'unity.exe';New-FixtureExecutable -Source $fakeSource -OutputPath $fakeCli
    $log=Join-Path $testRoot 'cli.log';$env:FAKE_UNITY_LOG=$log;$env:FAKE_UNITY_VERSION='1.0.0-beta.9'
    $workspace=Join-Path $testRoot 'all';New-Item -ItemType Directory -Path $workspace|Out-Null
    & $installer -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot $workspace -UnityCliPath $fakeCli | Out-Null
    $calls=@(Get-Content -LiteralPath $log)
    Assert-True ($calls.Count -eq 1 -and $calls[0] -eq '--version') 'Provider All must check the CLI dependency once, not once per installed copy'
    foreach($metadataPath in Get-ChildItem -LiteralPath $workspace -Filter '.agent-skill-installation.json' -File -Recurse -Force){
        $metadata=Get-Content -Raw -LiteralPath $metadataPath.FullName|ConvertFrom-Json
        Assert-True ($metadata.unityCliRequiredVersion -eq '1.0.0-beta.12' -and $metadata.unityCliDetectedVersion -eq '1.0.0-beta.9') 'Installation metadata must record required and detected CLI versions'
    }

    $installedSkill=Join-Path $workspace '.agents\skills\unity-scene-context\SKILL.md'
    Add-Content -LiteralPath $installedSkill -Value 'fixture customization'
    $customHash=(Get-FileHash -LiteralPath $installedSkill).Hash
    $refused=$false
    try { & $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $workspace -UnityCliPath $fakeCli | Out-Null }
    catch { $refused=$_.Exception.Message -match 'local changes' }
    Assert-True ($refused -and (Get-FileHash -LiteralPath $installedSkill).Hash -eq $customHash) 'Installation preserves differing local files without Force'
    & $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $workspace -UnityCliPath $fakeCli -Force | Out-Null
    Assert-True ((Get-FileHash -LiteralPath $installedSkill).Hash -eq (Get-FileHash -LiteralPath (Join-Path $repositoryRoot 'plugins\unity-scene-context\skills\unity-scene-context\SKILL.md')).Hash) 'Explicit Force restores managed skill content'

    # Opt-in installation retains tested beta.9 unless replacement is explicit.
    $retain=Join-Path $testRoot 'retain';New-Item -ItemType Directory -Path $retain|Out-Null
    $retainedWarnings=@();& $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $retain -UnityCliPath $fakeCli -InstallUnityCli -WarningVariable retainedWarnings|Out-Null
    Assert-True (-not (($retainedWarnings|Out-String) -match 'recommends Unity CLI')) 'Compatible beta.9 must be retained even with InstallUnityCli'
    $replace=Join-Path $testRoot 'replace';New-Item -ItemType Directory -Path $replace|Out-Null
    $replaceWarnings=@();& $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $replace -UnityCliPath $fakeCli -InstallUnityCli -ReplaceUnityCli -WhatIf -WarningVariable replaceWarnings|Out-Null
    Assert-True (($replaceWarnings|Out-String) -match 'recommends Unity CLI 1.0.0-beta.12') 'Explicit replacement targets beta.12'
    $env:FAKE_UNITY_VERSION='1.0.0-beta.12';$latest=Join-Path $testRoot 'latest';New-Item -ItemType Directory -Path $latest|Out-Null
    $latestWarnings=@();& $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $latest -UnityCliPath $fakeCli -InstallUnityCli -WarningVariable latestWarnings|Out-Null
    Assert-True (-not (($latestWarnings|Out-String) -match 'recommends Unity CLI')) 'Compatible beta.11 stays installed'
    $env:FAKE_UNITY_VERSION='1.0.0-beta.8';Clear-Content -LiteralPath $log
    $older=Join-Path $testRoot 'older';New-Item -ItemType Directory -Path $older|Out-Null
    $warnings=@();& $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $older -UnityCliPath $fakeCli -WarningVariable warnings | Out-Null
    Assert-True (($warnings|Out-String) -match 'recommends Unity CLI 1.0.0-beta.12' -and ($warnings|Out-String) -match 'installed Unity CLI is 1.0.0-beta.8') 'Older versions must produce exact actionable mismatch output'
    $metadata=Get-Content -Raw -LiteralPath (Join-Path $older '.agents\skills\unity-scene-context\.agent-skill-installation.json')|ConvertFrom-Json
    Assert-True ($metadata.unityCliDetectedVersion -eq '1.0.0-beta.8') 'Core skill installation must still succeed with an incompatible CLI'

    $env:FAKE_UNITY_VERSION='1.0.0';$preview=Join-Path $testRoot 'preview';New-Item -ItemType Directory -Path $preview|Out-Null
    $newerWarnings=@();& $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $preview -UnityCliPath $fakeCli -InstallUnityCli -WhatIf -WarningVariable newerWarnings | Out-Null
    Assert-True (($newerWarnings|Out-String) -match 'newer than tested releases') 'Newer versions remain probe-eligible without replacement'
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $preview '.agents\skills\unity-scene-context\.agent-skill-installation.json'))) '-WhatIf must not install the CLI or skill files'

    $oldPath=$env:PATH
    # Hosted runners can expose several copies; launch one executable, not an array.
    $fixturePowerShell=(Join-Path $PSHOME 'pwsh.exe')
    $fixtureGit=(Get-Command git.exe -CommandType Application | Select-Object -First 1).Source
    try{
        # The missing-CLI case must not depend on any tools installed on the host.
        $emptyPath=Join-Path $testRoot 'empty-path';New-Item -ItemType Directory -Path $emptyPath|Out-Null
        $env:PATH=$emptyPath
        $missing=Join-Path $testRoot 'missing';New-Item -ItemType Directory -Path $missing|Out-Null
        # Use a fresh process so PowerShell cannot reuse cached host CLI discovery.
        $missingCommand="`$ErrorActionPreference='Stop'; `$ProgressPreference='SilentlyContinue'; `$env:PATH='"+$emptyPath.Replace("'","''")+"'; function git { & '"+$fixtureGit.Replace("'","''")+"' @args }; & '"+$installer.Replace("'","''")+"' -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot '"+$missing.Replace("'","''")+"' 3>&1 6>&1 | Out-String"
        $missingWarnings=& $fixturePowerShell -NoProfile -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($missingCommand)))
        Assert-True ($LASTEXITCODE -eq 0) 'Missing CLI fixture process succeeds'
        Assert-True (($missingWarnings|Out-String) -match 'installed Unity CLI is <not installed>') 'A missing CLI must be reported without blocking core skill installation'
        Assert-True (Test-Path -LiteralPath (Join-Path $missing '.agents\skills\unity-scene-context\.agent-skill-installation.json')) 'Missing CLI still installs the core skill'
    }
    finally{$env:PATH=$oldPath}
    Write-Host "Unity CLI installer tests passed ($script:assertions assertions)."
}
finally{
    Remove-Item Env:FAKE_UNITY_LOG,Env:FAKE_UNITY_VERSION -ErrorAction SilentlyContinue
    $resolved=[IO.Path]::GetFullPath($testRoot);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if($resolved.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)-and(Test-Path -LiteralPath $resolved)){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
