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
function ObjectFiles([string]$Project){@((Get-ChildItem -LiteralPath (Join-Path $Project '.git\objects') -Recurse -File|ForEach-Object{$_.FullName.Substring($Project.Length)}|Sort-Object) -join "`n")}
New-Item -ItemType Directory -Path $testRoot|Out-Null
try{
    $project=Join-Path $testRoot 'project';New-Item -ItemType Directory -Force -Path (Join-Path $project 'Assets'),(Join-Path $project 'Packages'),(Join-Path $project 'ProjectSettings')|Out-Null
    Set-Content -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Value '%YAML 1.1' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $project 'Assets\Data.asset') -Value '%YAML 1.1' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $project 'Packages\manifest.json') -Value '{}' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $project 'ProjectSettings\ProjectVersion.txt') -Value 'm_EditorVersion: 6000.0.0f1' -Encoding UTF8
    git -C $project init -q;git -C $project config user.email fixture@example.invalid;git -C $project config user.name Fixture;git -C $project add .;git -C $project commit -qm baseline
    $fakeSource=@'
using System;
using System.IO;
public static class FakeUnityCli {
  public static int Main(string[] args) {
    string log=Environment.GetEnvironmentVariable("FAKE_UNITY_LOG");
    if(!String.IsNullOrEmpty(log)) File.AppendAllText(log,String.Join(" ",args)+"|objects="+(Environment.GetEnvironmentVariable("GIT_OBJECT_DIRECTORY")??"")+Environment.NewLine);
    if(Array.IndexOf(args,"--version")>=0){Console.Write(Environment.GetEnvironmentVariable("FAKE_UNITY_VERSION")??"1.0.0-beta.9");return 0;}
    string mode=Environment.GetEnvironmentVariable("FAKE_UNITY_MODE")??"ok";
    if(mode=="error"){Console.Error.Write("fixture failure");return 7;}
    if(mode=="malformed"){Console.Write("{");return 0;}
    bool index=Array.IndexOf(args,"--to")>=0;
    string json=index?Environment.GetEnvironmentVariable("FAKE_UNITY_INDEX_JSON"):Environment.GetEnvironmentVariable("FAKE_UNITY_JSON");
    Console.Write(File.ReadAllText(json));return 0;
  }
}
'@
    $fakeCli=Join-Path $testRoot 'unity.exe';Add-Type -TypeDefinition $fakeSource -OutputAssembly $fakeCli -OutputType ConsoleApplication
    $payloadPath=Join-Path $testRoot 'response.json';$indexPayloadPath=Join-Path $testRoot 'index-response.json';$logPath=Join-Path $testRoot 'cli.log'
    @'
{"success":true,"command":"vcs diff","data":{"uncertainMatches":0,"valuesTruncated":true,"changes":[
 {"change":"changed","confidence":"exact","object":{"anchor":4,"classId":4,"class":"Transform","name":"Root","stripped":false,"readable":true},"owner":{"anchor":1,"classId":1,"class":"GameObject","name":"Root","stripped":false,"readable":true},"hierarchyPath":"Root","prefabInstance":false,"values":[
  {"field":"m_LocalRotation","label":"rotation","from":"{x: 0, y: 0, z: 0, w: 1}","to":"{x: 0, y: 0, z: 0, w: -1}","truncated":false},
  {"field":"m_LocalEulerAngles","from":"{x: 0, y: 270, z: 0}","to":"{x: 0, y: -90, z: 0}"},
  {"field":"m_Weight","from":"1.000000","to":"1.000001"},
  {"field":"m_SignedZero","from":"-0","to":"0"},
  {"field":"m_LocalPosition","from":"{x: 0, y: 0, z: 0}","to":"{x: 1, y: 0, z: 0}"},
  {"field":"m_LocalPosition","from":"{x: 1, y: 0, z: 0}","to":"{x: 2, y: 0, z: 0}"},
  {"field":"m_Label","from":"left 7","to":"right 7"},
  {"field":"m_Empty","from":"","to":"set"}
 ]},
 {"change":"changed","confidence":"exact","object":{"anchor":114,"classId":114,"class":"Fixture.Component","name":null,"stripped":false,"readable":true},"hierarchyPath":"Root/Child","prefabInstance":true,"values":[{"field":"m_Value","from":"old","to":"new"}]},
 {"change":"changed","confidence":"exact","object":{"anchor":1001,"classId":1001,"class":"PrefabInstance","name":null,"stripped":false,"readable":true},"owner":null,"hierarchyPath":null,"prefabInstance":true,"values":[{"field":"m_Modification","label":"prefab overrides","from":"…value: 1…","to":"…value: 2…","truncated":true}]}
 ]},"errors":[],"warnings":["fixture warning"]}
'@|Set-Content -LiteralPath $payloadPath -Encoding UTF8
    @'
{"success":true,"command":"vcs diff","data":{"uncertainMatches":0,"valuesTruncated":false,"changes":[{"change":"changed","confidence":"exact","object":{"anchor":4,"classId":4,"class":"Transform","name":"Root","stripped":false,"readable":true},"owner":{"anchor":1,"classId":1,"class":"GameObject","name":"Root","stripped":false,"readable":true},"hierarchyPath":"Root","prefabInstance":false,"values":[{"field":"m_LocalPosition","from":"{x: 0, y: 0, z: 0}","to":"{x: 10, y: 0, z: 0}"}]}]},"errors":[],"warnings":[]}
'@|Set-Content -LiteralPath $indexPayloadPath -Encoding UTF8
    $env:FAKE_UNITY_VERSION='1.0.0-beta.9';$env:FAKE_UNITY_MODE='ok';$env:FAKE_UNITY_JSON=$payloadPath;$env:FAKE_UNITY_INDEX_JSON=$indexPayloadPath;$env:FAKE_UNITY_LOG=$logPath

    $run=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli,'-IncludeImpactSummary')
    Assert-True ($run.ExitCode -eq 0) 'Representative beta.9 JSON must succeed'
    $result=$run.Text|ConvertFrom-Json
    Assert-True ($result.totalChanges -eq 6 -and $result.counts.modified -eq 6) 'Only recognized numeric equivalences may be removed'
    Assert-True ($result.opaquePrefabOverrideGroups -eq 1 -and $result.warnings[-1] -match 'property-level details were not inferred') 'Opaque prefab override groups must be explicit'
    Assert-True ($result.truncation.cliValueTruncations -eq 1) 'CLI value truncation counts must be preserved'
    Assert-True ($result.impactSummary.coverage -eq 'partial' -and $result.impactSummary.unclassifiedOpaquePrefabOverrideGroups -eq 1) 'Opaque override groups must make impact coverage partial'
    $transform=@($result.groups|Where-Object component -eq Transform)[0]
    Assert-True ($transform.object.anchor -eq 4 -and $transform.owner.name -eq 'Root') 'CLI identity metadata must be retained'
    Assert-True (@($transform.properties|Where-Object property -eq m_LocalPosition)[0].occurrences -eq 2) 'Repeated component properties must be grouped'
    Assert-True (@($transform.properties|Where-Object property -eq m_Label).Count -eq 1) 'Text containing equal numbers must remain changed'
    Assert-True (@($transform.properties|Where-Object property -eq m_Empty).Count -eq 1) 'Empty-to-nonempty values must remain changed'
    Assert-True (@($result.impactSummary.categories|Where-Object category -eq transforms).Count -eq 1) 'Impact categories must be derived from structured fields'

    $bounded=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli,'-MaxGroups','1','-MaxPropertiesPerGroup','1')
    $boundedResult=$bounded.Text|ConvertFrom-Json
    Assert-True ($boundedResult.groups.Count -eq 1 -and $boundedResult.truncation.omittedGroups -eq 2 -and $boundedResult.truncation.omittedProperties -eq 4) 'Bounded output must report exact omitted counts'

    Set-Content -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Value '%YAML 1.1 staged' -Encoding UTF8;git -C $project add Assets/Scene.unity
    $expectedIndexBlob=(git -C $project rev-parse ':Assets/Scene.unity').Trim()
    Set-Content -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Value '%YAML 1.1 worktree' -Encoding UTF8
    $indexHashBefore=(Get-FileHash -LiteralPath (Join-Path $project '.git\index') -Algorithm SHA256).Hash;$headBefore=(git -C $project rev-parse HEAD).Trim();$objectsBefore=(ObjectFiles $project);$worktreeBefore=(Get-FileHash -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Algorithm SHA256).Hash
    $indexRun=Invoke-Helper @('-UnityProjectRoot',$project,'-AssetPath','Assets/Scene.unity','-UnityCliPath',$fakeCli,'-Source','Index')
    Assert-True ($indexRun.ExitCode -eq 0) "Index semantic analysis must succeed: $($indexRun.Text)"
    $indexResult=$indexRun.Text|ConvertFrom-Json
    Assert-True ($indexResult.candidate.kind -eq 'index' -and $indexResult.candidate.blobSha -eq $expectedIndexBlob) 'Index provenance must report the snapshotted blob'
    Assert-True ($indexResult.totalChanges -eq 1 -and $indexResult.groups[0].properties[0].after -match 'x: 10') 'Index source must use the index CLI response'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $project '.git\index') -Algorithm SHA256).Hash -eq $indexHashBefore) 'Index analysis must not modify the Git index'
    Assert-True ((git -C $project rev-parse HEAD).Trim() -eq $headBefore -and (ObjectFiles $project) -eq $objectsBefore) 'Index analysis must not change refs or repository objects'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $project 'Assets\Scene.unity') -Algorithm SHA256).Hash -eq $worktreeBefore) 'Index analysis must not change the worktree'
    $indexLog=(Get-Content -LiteralPath $logPath|Select-Object -Last 1)
    Assert-True ($indexLog -match '--to [0-9a-f]{40}' -and $indexLog -match 'objects=.*unity-scene-context-git-objects-') 'Unity CLI must receive the temporary commit and object database'
    Assert-True (@(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'unity-scene-context-git-objects-*').Count -eq 0) 'Temporary object databases must be removed'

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
    Remove-Item Env:FAKE_UNITY_VERSION,Env:FAKE_UNITY_MODE,Env:FAKE_UNITY_JSON,Env:FAKE_UNITY_INDEX_JSON,Env:FAKE_UNITY_LOG -ErrorAction SilentlyContinue
    $resolved=[IO.Path]::GetFullPath($testRoot);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if($resolved.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)-and(Test-Path -LiteralPath $resolved)){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
