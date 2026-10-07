#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$ErrorActionPreference='Stop'
$scripts=Join-Path $PSScriptRoot '..\plugins\unity-scene-context\skills\unity-scene-context\scripts'
Import-Module (Join-Path $scripts 'unity-cli-support.psm1') -Force -DisableNameChecking
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('scene-cli-tests-'+[guid]::NewGuid().ToString('N'))
$assertions=0
function Check($condition,[string]$message){$script:assertions++;if(-not $condition){throw $message}}
function Reject([scriptblock]$call,[string]$message){$failed=$false;try{& $call}catch{$failed=$true};Check $failed $message}
[void](New-Item -ItemType Directory -Path $fixture)
try {
 $source=@'
using System;
using System.IO;
using System.Threading;
public class SceneCliFixture {
 public static int Main(string[] args) {
  string mode=Environment.GetEnvironmentVariable("SCENE_CLI_MODE")??"";
  File.AppendAllText(Environment.GetEnvironmentVariable("SCENE_CLI_LOG"),String.Join(" ",args)+Environment.NewLine);
  if(args[0]=="hang"){Thread.Sleep(10000);return 0;}
  if(args[0]=="flood"){Console.Error.Write(new string('x',100000));return 0;}
  if(args[0]=="--version"){Console.Write(Environment.GetEnvironmentVariable("SCENE_CLI_VERSION"));return 0;}
  if(Array.IndexOf(args,"--help")>=0){
   if(mode=="emptyHelp")return 0;
   string path=args[0]+(args[0]=="vcs"?" "+args[1]:"");
   Console.Write("Usage: unity "+path+" [options]\n--format <format> --non-interactive --project-path <path> --port <port> --detail <level> --query <query> --limit <count> --caller <name> --skill <name> --timeout <seconds> --until-ready --from <ref> --to <ref>");
   if(mode!="noGrep")Console.Write(" --grep <pattern>");return 0;
  }
  if(args[0]=="commands"){
   if(Array.IndexOf(args,"--grep")>=0)Console.Write("{\"success\":true,\"data\":{\"matches\":[{\"kind\":\"command\",\"name\":\"vcs diff\"},{\"kind\":\"plugin\",\"name\":\"tool\",\"installed\":false}]}}");
   else Console.Write("{\"success\":true,\"data\":{\"commands\":[{\"name\":\"vcs\",\"subcommands\":[{\"name\":\"diff\"}]}]}}");return 0;
  }
  if(args[0]=="status"){
   string project=Environment.GetEnvironmentVariable("SCENE_CLI_ROOT").Replace("\\","\\\\");
   if(mode=="collision")project+="-other";
   string role=mode=="virtual"?"virtual-player":"editor";
   int pid=mode=="wrongPid"?999:123;
   bool wait=Array.IndexOf(args,"--until-ready")>=0;
   string state=mode=="busy"&&!wait?"compiling":"ready";
   if(mode=="noPipeline"){Console.Write("{\"success\":false,\"data\":{\"instances\":[]},\"warnings\":[\"Visibility incomplete\"]}");return 1;}
   Console.Write("{\"success\":true,\"data\":{\"instances\":[{\"project\":\""+project+"\",\"pid\":"+pid+",\"port\":1234,\"role\":\""+role+"\",\"state\":\""+state+"\"}]}}");return 0;
  }
  if(args[0]=="command"){
   if(Array.IndexOf(args,"--detail")>=0){
    if(mode=="tags"){Console.Write("{\"success\":true,\"data\":{\"tags\":[]}}");return 0;}
    Console.Write("{\"success\":true,\"data\":{\"commands\":[{\"name\":\"console_status\"},{\"name\":\"console\",\"parameters\":[{\"name\":\"tail\"},{\"name\":\"level\"}]}]}}");return 0;}
   if(args[1]=="console" && mode=="bigConsole"){
    Console.Write("{\"success\":true,\"data\":{\"result\":{\"entries\":[{\"level\":\"error\",\"message\":\""+new string('x',20000)+"\"}],\"counts\":{\"error\":1,\"warn\":0,\"log\":0},\"groundTruth\":null,\"dropped\":false,\"reset\":false}}}");return 0;}
   if(args[1]=="console_status")Console.Write("{\"success\":true,\"data\":{\"result\":{\"entries\":[],\"counts\":{\"error\":0,\"warn\":0,\"log\":1},\"groundTruth\":{\"compilationFailed\":false,\"compiling\":false,\"ageMs\":10,\"consoleErrors\":0,\"consoleWarnings\":0,\"consoleLogs\":1},\"dropped\":false,\"reset\":false}}}");
   else Console.Write("{\"success\":true,\"data\":{\"result\":{\"entries\":[],\"counts\":{\"error\":0,\"warn\":0,\"log\":1},\"groundTruth\":null,\"dropped\":false,\"reset\":false}}}");return 0;
  }
  return 2;
 }
}
'@
 $exe=Join-Path $fixture 'unity.exe';New-FixtureExecutable -Source $source -OutputPath $exe
 $env:SCENE_CLI_ROOT=$fixture;$env:SCENE_CLI_LOG=Join-Path $fixture 'calls.log';$env:SCENE_CLI_MODE=''
 foreach($version in @('1.0.0-beta.9','1.0.0-beta.11','1.0.0-beta.12')){Check ((Get-SceneCliVersionClass $version) -eq 'tested') 'Tested release eligible'}
 foreach($version in @('1.0.0-beta.13','1.0.0','1.1.0','2.0.0','2.0.0-beta.1')){Check ((Get-SceneCliVersionClass $version) -eq 'newerUntested') 'Newer release eligible'}
 foreach($version in @('garbage','v1.0.0','01.0.0','1.0.0-beta.01','1.0.0-beta.8','1.0.0-beta.10')){Check ((Get-SceneCliVersionClass $version) -eq 'unsupported') 'Invalid or untested older release rejected'}
 Check ((Compare-SceneCliVersion '1.0.0-beta.12' '1.0.0-beta.9') -gt 0) 'Numeric prerelease ordering'
 $env:SCENE_CLI_VERSION='2.0.0';$cli=New-SceneCliState $fixture $exe
 Check (Test-SceneCliOperation $cli 'diff' $fixture) 'Future version exact operation probe'
 Check (-not (Test-SceneCliOperation $cli 'eval' $fixture)) 'Undeclared operation rejected'
 $env:SCENE_CLI_MODE='emptyHelp';$cli=New-SceneCliState $fixture $exe
 Check (-not (Test-SceneCliOperation $cli 'diff' $fixture)) 'Exit zero without help is insufficient'
 $env:SCENE_CLI_MODE='';$cli=New-SceneCliState $fixture $exe
 $matches=@(Find-SceneCliCommands $cli $fixture 'vcs');Check ($matches.Count -eq 2) 'Search preserves uninstalled plugin as discovery only'
 $env:SCENE_CLI_MODE='noGrep';$cli=New-SceneCliState $fixture $exe
 $matches=@(Find-SceneCliCommands $cli $fixture 'vcs');Check ($matches.Count -eq 2) 'Legacy manifest local search fallback'
 $env:SCENE_CLI_MODE='busy'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
 Check ($d.ready -and $d.editor.pid -eq 123 -and $d.console.console_status) 'Scoped readiness wait and read-only console counts'
 $log=Get-Content -Raw $env:SCENE_CLI_LOG
 Check ($log -match '--until-ready' -and $log -match '--port 1234' -and $log -match '--skill unity-scene-context') 'Wait scoping and invocation labels'
 Check ($log -notmatch 'command console ') 'Recovery never reads console entries'
 $env:SCENE_CLI_MODE=''
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 Check ($d.console.console) 'Explicit bounded console errors'
 $env:SCENE_CLI_MODE='bigConsole'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 Check ($d.truncated -and -not $d.console -and [Text.Encoding]::UTF8.GetByteCount(($d|ConvertTo-Json -Depth 20 -Compress)) -le 16384) 'Diagnostic payload explicitly clipped to 16 KiB'
 $env:SCENE_CLI_MODE='tags'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -TimeoutSeconds 5
 Check ($d.errors.Count -gt 0 -and -not $d.console) 'Tag index cannot be interpreted as executable command discovery'
 foreach($mode in @('collision','virtual','wrongPid','noPipeline')){
  $env:SCENE_CLI_MODE=$mode
  $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
  Check (-not $d.ready -and $d.errors.Count) 'Ambiguous/invisible Editor cannot establish readiness'
 }
 Check ($d.warnings -contains 'Visibility incomplete') 'Visibility warning preserved'
 $watch=[Diagnostics.Stopwatch]::StartNew()
 Reject {Invoke-SceneCliProcess $exe @('hang') $fixture -TimeoutMilliseconds 100} 'Process timeout enforced'
 Check ($watch.ElapsedMilliseconds -lt 2000) 'Timeout stops launched process promptly'
 Reject {Invoke-SceneCliProcess $exe @('flood') $fixture -MaxBytes 1000} 'Stderr budget enforced'
 $cli=New-SceneCliState $fixture $exe
 Reject {Read-SceneCliEnvelope ([pscustomobject]@{ExitCode=0;Text='{"success":false,"data":{"changes":[]}}'}) $cli 'diff'} 'False success rejected'
 Reject {Assert-SceneCliVcsData ([pscustomobject]@{}) 'diff'} 'Missing collection is incompatible'
 Reject {Assert-SceneCliVcsData ('{"changes":[{"object":{"anchor":1,"classId":1},"change":"changed","confidence":"exact","fromObject":{"anchor":2,"classId":1}}]}'|ConvertFrom-Json) 'diff'} 'Partial identity pair rejected'
 Assert-SceneCliVcsData ('{"changes":[],"newField":true}'|ConvertFrom-Json) 'diff';Check $true 'Extra response fields tolerated'
 Write-Output "CLI support assertions: $assertions"
} finally {
 Remove-Item Env:SCENE_CLI_ROOT,Env:SCENE_CLI_LOG,Env:SCENE_CLI_MODE,Env:SCENE_CLI_VERSION -ErrorAction SilentlyContinue
 $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+'\'
 if($full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $full -Recurse -Force}
}
