#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
$helper=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-unity-vcs-diff.ps1'
$root=Join-Path ([IO.Path]::GetTempPath()) ('unity-adapter-tests-'+[guid]::NewGuid().ToString('N'))
$assertions=0
function Check($condition,$message){$script:assertions++;if(-not $condition){throw $message}}
try {
 foreach($name in @('Assets','Packages','ProjectSettings')){[void](New-Item -ItemType Directory -Path (Join-Path $root $name) -Force)}
 git -C $root init -q;git -C $root config user.name Test;git -C $root config user.email test@invalid
 $base="--- !u!114 &1`nMonoBehaviour:`n  m_Name: Fixture`n  value: 1`n"
 [IO.File]::WriteAllText((Join-Path $root 'Assets/Test.asset'),$base)
 git -C $root add .;git -C $root commit -qm base
 [IO.File]::WriteAllText((Join-Path $root 'Assets/Test.asset'),$base.Replace('value: 1','value: 2'))
 $fake=@'
using System;
using System.IO;
public class AdapterFixture {
 public static int Main(string[] args){
  File.AppendAllText(Environment.GetEnvironmentVariable("ADAPTER_LOG"),String.Join(" ",args)+"|"+(Environment.GetEnvironmentVariable("GIT_OBJECT_DIRECTORY")??"")+Environment.NewLine);
  if(Array.IndexOf(args,"--version")>=0){Console.Write(Environment.GetEnvironmentVariable("ADAPTER_VERSION"));return 0;}
  if(Array.IndexOf(args,"--help")>=0){Console.Write("Usage: unity "+args[0]+" "+args[1]+" [options] <path>\n--from <ref> --to <ref> --format <format> --non-interactive");return 0;}
  if(args.Length>0 && args[0]=="commands"){Console.Write("{\"data\":{\"commands\":[{\"name\":\"vcs\",\"subcommands\":[{\"name\":\"diff\"}]}]}}");return 0;}
  if(!Directory.Exists(Path.Combine(Environment.CurrentDirectory,".git","objects")))return 8;
  string mode=Environment.GetEnvironmentVariable("ADAPTER_MODE");
  if(mode=="error")return 7;if(mode=="malformed"){Console.Write("{");return 0;}
  string aggregate=mode=="aggregate"?"true":"false";
  string individual=mode=="individual"?"true":"false";
  Console.Write("{\"success\":true,\"data\":{\"valuesTruncated\":"+aggregate+",\"uncertainMatches\":1,\"changes\":[{\"object\":{\"anchor\":1,\"classId\":114},\"hierarchyPath\":\"Attributed\",\"confidence\":\"exact\",\"change\":\"changed\",\"values\":[{\"field\":\"value\",\"from\":\"opaque\",\"to\":\"opaque\",\"truncated\":"+individual+"}]}]}}");return 0;
 }
}
'@
 $exe=Join-Path $root 'unity.exe';New-FixtureExecutable -Source $fake -OutputPath $exe
 $env:ADAPTER_LOG=Join-Path $root 'cli.log';$head=(git -C $root rev-parse HEAD).Trim();$index=(Get-FileHash (Join-Path $root '.git/index')).Hash;$objects=@(Get-ChildItem (Join-Path $root '.git/objects') -File -Recurse).Count
 foreach($version in @('1.0.0-beta.9','2.0.0')){
  $env:ADAPTER_VERSION=$version
  foreach($mode in @('aggregate','individual','error','malformed')){
   $env:ADAPTER_MODE=$mode
   $text=& $helper -UnityProjectRoot $root -AssetPath Assets/Test.asset -UnityCliPath $exe
   $data=$text|ConvertFrom-Json
   Check ($data.success -and $data.totalChanges -eq 1 -and $data.groups[0].properties[0].after.value -eq 2) 'Exact candidate bytes despite CLI output'
   Check ([Text.Encoding]::UTF8.GetByteCount($text) -le 16384 -and $text -notmatch 'opaque"') 'CLI payload stays outside model output'
   if($mode -in @('aggregate','individual')){Check ($data.provider -eq 'unity-cli+serialized' -and $data.truncation.cliValueTruncations -eq 1) 'Both inconsistent CLI truncation flags';Check ($data.groups[0].objectPath -eq 'Attributed') 'CLI attribution'}else{Check ($data.provider -eq 'offline-exact' -and $data.warnings.Count -gt 0) 'CLI failures fall back'}
  }
 }
 $log=Get-Content -Raw -LiteralPath $env:ADAPTER_LOG
 Check ($log -match 'vcs diff --help' -and $log -match '--from [a-f0-9]{40} --to [a-f0-9]{40}.*unity-scene-context-git-[a-f0-9]+[\\/]\.git[\\/]objects') 'Discovery and snapshot comparison in a separate Git repository'
 $env:ADAPTER_VERSION='1.0.0-beta.8';$data=(& $helper -UnityProjectRoot $root -AssetPath Assets/Test.asset -UnityCliPath $exe)|ConvertFrom-Json
 Check ($data.provider -eq 'offline-exact' -and $data.warnings -match 'Unsupported') 'Untested versions stay offline'
 $data=(& $helper -UnityProjectRoot $root -AssetPath Assets/Test.asset -UnityCliPath (Join-Path $root 'missing.exe'))|ConvertFrom-Json
 Check ($data.success -and $data.provider -eq 'offline-exact') 'Missing executable stays offline'
 Check ((git -C $root rev-parse HEAD).Trim() -eq $head -and (Get-FileHash (Join-Path $root '.git/index')).Hash -eq $index) 'Refs and index unchanged on failures'
 Check (@(Get-ChildItem (Join-Path $root '.git/objects') -File -Recurse).Count -eq $objects) 'No permanent objects'
 Check ([IO.File]::ReadAllText((Join-Path $root 'Assets/Test.asset')) -eq $base.Replace('value: 1','value: 2')) 'Authored bytes unchanged'
 Write-Output "CLI adapter assertions: $assertions (tested and future releases)"
}finally{
 Remove-Item Env:ADAPTER_LOG,Env:ADAPTER_VERSION,Env:ADAPTER_MODE -ErrorAction SilentlyContinue
 $full=[IO.Path]::GetFullPath($root);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar;if($full.StartsWith($temp,(Get-AgentPathComparison)) -and (Test-Path -LiteralPath $full)){Remove-Item -LiteralPath $full -Recurse -Force}
}
