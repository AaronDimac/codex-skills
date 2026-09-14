[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$repositoryRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$helper=Join-Path $repositoryRoot 'plugins\unity-scene-context\skills\unity-scene-context\scripts\invoke-unity-vcs-diff.ps1'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('unity-vcs-diff-tests-'+[Guid]::NewGuid().ToString('N'))
$script:assertions=0
function Assert-True([bool]$Condition,[string]$Message){$script:assertions++;if(-not$Condition){throw "Assertion failed: $Message"}}
function Invoke-Helper([string[]]$Arguments){
    $previous=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$output=& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $helper @Arguments 2>&1;$exitCode=$LASTEXITCODE}
    finally{$ErrorActionPreference=$previous}
    [pscustomobject]@{ExitCode=$exitCode;Text=($output|Out-String)}
}
New-Item -ItemType Directory -Path $testRoot|Out-Null
try{
    $project=Join-Path $testRoot 'project';New-Item -ItemType Directory -Force -Path (Join-Path $project 'Assets'),(Join-Path $project 'Packages'),(Join-Path $project 'ProjectSettings')|Out-Null
    Set-Content -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Value '%YAML 1.1' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $project 'Assets\Data.asset') -Value '%YAML 1.1' -Encoding UTF8
    $fakeSource=@'
using System;
using System.IO;
public static class FakeUnityCli {
  public static int Main(string[] args) {
    string log=Environment.GetEnvironmentVariable("FAKE_UNITY_LOG");
    if(!String.IsNullOrEmpty(log)) File.AppendAllText(log,String.Join(" ",args)+Environment.NewLine);
    if(Array.IndexOf(args,"--version")>=0){Console.Write(Environment.GetEnvironmentVariable("FAKE_UNITY_VERSION")??"1.0.0-beta.9");return 0;}
    string mode=Environment.GetEnvironmentVariable("FAKE_UNITY_MODE")??"ok";
    if(mode=="error"){Console.Error.Write("fixture failure");return 7;}
    if(mode=="malformed"){Console.Write("{");return 0;}
    Console.Write(File.ReadAllText(Environment.GetEnvironmentVariable("FAKE_UNITY_JSON")));return 0;
  }
}
'@
    $fakeCli=Join-Path $testRoot 'unity.exe';Add-Type -TypeDefinition $fakeSource -OutputAssembly $fakeCli -OutputType ConsoleApplication
    $payloadPath=Join-Path $testRoot 'response.json'
    @'
{"success":true,"command":"vcs diff","data":{"changes":[
 {"change":"changed","object":{"class":"Transform"},"hierarchyPath":"Root","prefabInstance":false,"changedFields":["m_LocalRotation","m_LocalEulerAngles","m_Weight","m_LocalPosition"],"values":[
  {"field":"m_LocalRotation","from":"{x: 0, y: 0, z: 0, w: 1}","to":"{x: 0, y: 0, z: 0, w: -1}"},
  {"field":"m_LocalEulerAngles","from":"{x: 0, y: 270, z: 0}","to":"{x: 0, y: -90, z: 0}"},
  {"field":"m_Weight","from":"1.000000","to":"1.000001"},
  {"field":"m_LocalPosition","from":"{x: 0, y: 0, z: 0}","to":"{x: 1, y: 0, z: 0}"},
  {"field":"m_LocalPosition","from":"{x: 1, y: 0, z: 0}","to":"{x: 2, y: 0, z: 0}"}
 ]},
 {"change":"changed","object":{"class":"Fixture.Component"},"hierarchyPath":"Root/Child","prefabInstance":true,"changedFields":["m_Value"],"values":[{"field":"m_Value","from":"old","to":"new"}]}
]},"errors":[],"warnings":["fixture warning"]}
'@|Set-Content -LiteralPath $payloadPath -Encoding UTF8
    $env:FAKE_UNITY_VERSION='1.0.0-beta.9';$env:FAKE_UNITY_MODE='ok';$env:FAKE_UNITY_JSON=$payloadPath
    $run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli,'-MaxGroups','1','-MaxPropertiesPerGroup','1')
    Assert-True ($run.ExitCode -eq 0) 'Representative beta.9 JSON must succeed'
    $result=$run.Text|ConvertFrom-Json
    Assert-True ($result.totalChanges -eq 3 -and $result.counts.modified -eq 3) 'Equivalent rotations and insignificant numbers must be removed from counts'
    Assert-True ($result.groups.Count -eq 1 -and $result.groups[0].properties[0].occurrences -eq 2) 'Repeated component properties must be grouped'
    Assert-True ($result.truncation.omittedGroups -eq 1 -and $result.truncation.omittedProperties -eq 1) 'Omitted group and property counts must be exact'
    Assert-True ($result.warnings[0] -eq 'fixture warning') 'CLI warnings must be preserved'

    $env:FAKE_UNITY_VERSION='1.0.0-beta.8';$run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0 -and ($run.Text|ConvertFrom-Json).errors[0] -match 'requires Unity CLI 1.0.0-beta.9') 'Older CLI versions must be rejected'
    $env:FAKE_UNITY_VERSION='1.0.0';$run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0) 'Newer CLI versions must also be incompatible'
    $env:FAKE_UNITY_VERSION='1.0.0-beta.9';$env:FAKE_UNITY_MODE='error';$run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0 -and ($run.Text|ConvertFrom-Json).errors[0] -match 'exit code 7') 'Nonzero CLI exits must be normalized'
    $env:FAKE_UNITY_MODE='malformed';$run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0 -and ($run.Text|ConvertFrom-Json).errors[0] -match 'malformed JSON') 'Malformed JSON must be normalized without raw output'
    $env:FAKE_UNITY_MODE='ok'
    $run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',(Join-Path $testRoot 'missing-unity.exe'))
    Assert-True ($run.ExitCode -ne 0 -and ($run.Text|ConvertFrom-Json).errors[0] -match 'does not identify a file') 'Missing CLI paths must produce bounded structured errors'
    $run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Data.asset','-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0 -and $run.Text -match 'raw git diff is not used') 'Unsupported extensions must not fall back to Git'
    $outside=Join-Path $testRoot 'Outside.unity';Set-Content -LiteralPath $outside -Value '%YAML 1.1'
    $run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath',$outside,'-UnityCliPath',$fakeCli)
    Assert-True ($run.ExitCode -ne 0 -and $run.Text -match 'inside UnityProjectRoot') 'Paths outside the project must be rejected'
    Write-Host "Unity VCS diff tests passed ($script:assertions assertions)."
}
finally{
    Remove-Item Env:FAKE_UNITY_VERSION,Env:FAKE_UNITY_MODE,Env:FAKE_UNITY_JSON,Env:FAKE_UNITY_LOG -ErrorAction SilentlyContinue
    $resolved=[IO.Path]::GetFullPath($testRoot);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if($resolved.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)-and(Test-Path -LiteralPath $resolved)){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
