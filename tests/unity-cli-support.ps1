#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
$scripts=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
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
   if(mode=="parent")project=Path.GetDirectoryName(Environment.GetEnvironmentVariable("SCENE_CLI_ROOT")).Replace("\\","\\\\");
   string role=mode=="virtual"?"virtual-player":"editor";
   int pid=mode=="wrongPid"?999:123;
   bool wait=Array.IndexOf(args,"--until-ready")>=0;
   if(mode.StartsWith("wait") && wait){
    if(mode=="waitPid")pid=999;
    if(mode=="waitSibling")project+="-other";
    if(mode=="waitParent")project=Path.GetDirectoryName(Environment.GetEnvironmentVariable("SCENE_CLI_ROOT")).Replace("\\","\\\\");
    if(mode=="waitVirtual")role="virtual-player";
   }
   if(mode.StartsWith("blocked") || mode=="contradictory" || (mode=="waitBlocked" && wait)){
    string details=mode=="blockedMissing"?"":mode=="blockedMalformed"?",\"blockedBy\":{\"level\":[],\"title\":42}":mode=="blockedString"?",\"blockedBy\":\"Save scene?\"":",\"blockedBy\":{\"level\":\"modal\",\"title\":\"Save scene?\"}";
    if(mode=="blockedWrongPid")pid=999;
   if(mode=="blockedVirtual")role="virtual-player";
    if(mode=="blockedSibling")project+="-other";
    if(mode=="blockedParent")project=Path.GetDirectoryName(Environment.GetEnvironmentVariable("SCENE_CLI_ROOT")).Replace("\\","\\\\");
    bool success=mode=="contradictory";
    string duplicate=mode=="blockedDuplicate"?",{\"project\":\""+project+"\",\"pid\":999,\"role\":\"editor\",\"state\":\"ready\"}":"";
    string vp=mode=="blockedVpId"?",\"vpId\":1":"";
    string errors="{\"code\":\"STATUS_BLOCKED_BY_DIALOG\",\"message\":\"Editor blocked\"}";
    if(mode=="blockedLarge"){
     errors="";for(int n=0;n<20;n++){if(n>0)errors+=",";errors+="{\"code\":\"STATUS_BLOCKED_BY_DIALOG\",\"message\":\""+new string('\u96ea',2000)+"\"}";}
    }
    Console.Write("{\"success\":"+(success?"true":"false")+",\"errors\":["+errors+"],\"data\":{\"instances\":[{\"project\":\""+project+"\",\"pid\":"+pid+",\"role\":\""+role+"\",\"state\":\""+(success?"ready":"starting")+"\""+details+vp+"}"+duplicate+"]}}");return success?0:1;
   }
   string state=(mode=="busy"||mode.StartsWith("wait"))&&!wait?"compiling":"ready";
   if(mode=="noPipeline"){Console.Write("{\"success\":false,\"data\":{\"instances\":[]},\"warnings\":[\"Visibility incomplete\"]}");return 1;}
   Console.Write("{\"success\":true,\"data\":{\"instances\":[{\"project\":\""+project+"\",\"pid\":"+pid+",\"port\":1234,\"role\":\""+role+"\",\"state\":\""+state+"\"}]}}");return 0;
  }
  if(args[0]=="command"){
   if(mode.StartsWith("grouped")){
    if(Array.IndexOf(args,"--detail")>=0){
     string readOnly=mode=="groupedUnsafe"?"false":"true";
     Console.Write("{\"commands\":[{\"command\":\"console status\",\"name\":\"status\",\"readOnly\":true},{\"command\":\"console clear\",\"name\":\"clear\",\"readOnly\":false},{\"command\":\"console get\",\"name\":\"get\",\"readOnly\":"+readOnly+",\"parameters\":[{\"name\":\"tail\"},{\"name\":\"level\"}]}]}");return 0;
    }
    int group=Array.IndexOf(args,"console");
    if(group<0 || group+1==args.Length || (args[group+1]!="status" && args[group+1]!="get"))return 2;
    if(args[group+1]=="get" && mode=="groupedInvalid"){Console.Write("{\"success\":false,\"entries\":[]}");return 0;}
    Console.Write("{\"entries\":[],\"counts\":{\"error\":0,\"warn\":0,\"log\":1},\"groundTruth\":null,\"dropped\":false,\"reset\":false}");return 0;
   }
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
 foreach($version in @('1.0.0-beta.9','1.0.0-beta.11','1.0.0-beta.12','1.0.0-beta.13','1.1.0','1.2.0','1.3.0')){Check ((Get-SceneCliVersionClass $version) -eq 'tested') 'Tested release eligible'}
 foreach($version in @('1.0.0-beta.14','1.0.0','1.0.1','2.0.0','2.0.0-beta.1')){Check ((Get-SceneCliVersionClass $version) -eq 'newerUntested') 'Intervening and future releases remain eligible'}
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
 Check ($log -match '--until-ready' -and $log -match '--port 1234' -and $log -notmatch '--caller|--skill') 'Wait scoping and console commands use flags available in both CLI versions'
 Check ($log -notmatch 'command console ') 'Recovery never reads console entries'
 $env:SCENE_CLI_MODE=''
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 Check ($d.console.console) 'Explicit bounded console errors'
 $env:SCENE_CLI_VERSION='1.1.0';$env:SCENE_CLI_MODE='grouped';Clear-Content $env:SCENE_CLI_LOG
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 $log=Get-Content -Raw $env:SCENE_CLI_LOG
 Check ($d.operationStates.console_status -eq 'validated' -and $d.operationStates.console -eq 'validated' -and $log -match 'console get -- --tail 20 --level error' -and $log -notmatch 'console clear') 'Grouped console commands preserve bounded results and the exact allowlist'
 Clear-Content $env:SCENE_CLI_LOG
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadinessOnly -TimeoutSeconds 5 -ExpectedEditorProcessId 123
 $log=Get-Content -Raw $env:SCENE_CLI_LOG
 Check ($d.ready -and $d.editor.pid -eq 123 -and $null -eq $d.console -and $log -notmatch '(?m)^command\b') 'Installer readiness checks exact Editor status without sending console commands'
 $env:SCENE_CLI_MODE='groupedUnsafe'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 Check ($d.operationStates.console_status -eq 'validated' -and -not $d.console.console) 'A grouped read must be advertised as read-only'
 $env:SCENE_CLI_MODE='groupedInvalid'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -ReadConsoleErrors -TimeoutSeconds 5
 Check ($d.ready -and $d.operationStates.console -eq 'incompatible' -and -not $d.console.console) 'A malformed grouped read fails without disturbing readiness'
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
 $env:SCENE_CLI_VERSION='1.0.0-beta.13'
 foreach($mode in @('blocked','blockedMissing','blockedMalformed','blockedString','contradictory')){
   Clear-Content $env:SCENE_CLI_LOG;$env:SCENE_CLI_MODE=$mode
   $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
   Check ($d.errorCategory -eq 'editor_blocked_by_dialog' -and -not $d.ready -and $d.statusErrors[0].code -eq 'STATUS_BLOCKED_BY_DIALOG' -and $d.errors -contains 'Editor blocked') 'Blocked status preserves structured and string errors, including contradictory envelopes'
   Check ((Get-Content -Raw $env:SCENE_CLI_LOG) -notmatch '--until-ready|command ') 'Blocked Editor sends no wait or console calls'
   if($mode -in @('blockedMissing','blockedMalformed','blockedString')){Check ($null -eq $d.blockedBy) 'Invalid optional details cannot crash diagnostics'}else{Check ($d.blockedBy.title -eq 'Save scene?') 'Dialog details normalized'}
 }
 foreach($mode in @('blockedWrongPid','blockedVirtual','blockedVpId','blockedDuplicate','blockedSibling','blockedParent')){
  $env:SCENE_CLI_MODE=$mode
  $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
  Check (-not $d.errorCategory -and -not $d.blockedBy -and -not $d.ready) 'Dialog cannot bypass Editor identity checks'
 }
 $env:SCENE_CLI_MODE='blocked'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -TimeoutSeconds 5
 Check (-not $d.errorCategory -and -not $d.ready) 'Unknown expected PID cannot establish dialog identity'
 $env:SCENE_CLI_MODE='';$d=Invoke-SceneCliDiagnostics $fixture $exe -TimeoutSeconds 5 -ExpectedEditorProcessId 123
 Check ($d.ready -and -not $d.blockedBy -and -not $d.errorCategory) 'A new diagnostic after resolution has no cached blocked state'
 foreach($mode in @('waitPid','waitSibling','waitParent','waitVirtual')){
  $env:SCENE_CLI_MODE=$mode
  $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
  Check (-not $d.ready -and ($d.errors -join ' ') -match 'different Editor') 'Readiness wait must revalidate exact path, PID and main Editor role'
 }
 $env:SCENE_CLI_MODE='waitBlocked'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
 Check ($d.errorCategory -eq 'editor_blocked_by_dialog' -and $d.operationStates.wait -eq 'failed' -and $d.statusErrors[0].code -eq 'STATUS_BLOCKED_BY_DIALOG' -and -not $d.ready) 'A dialog that appears during waiting stops subsequent bridge recovery'
 $env:SCENE_CLI_MODE='blockedLarge'
 $d=Invoke-SceneCliDiagnostics $fixture $exe -WaitUntilReady -TimeoutSeconds 5 -ExpectedEditorProcessId 123
 Check ($d.truncated -and $d.errorCategory -eq 'editor_blocked_by_dialog' -and $d.statusErrors[0].code -eq 'STATUS_BLOCKED_BY_DIALOG' -and [Text.Encoding]::UTF8.GetByteCount(($d | ConvertTo-Json -Depth 20 -Compress)) -le 16384) 'Structured Unicode errors remain bounded without losing blocked classification'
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
 $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
 if($full.StartsWith($temp,(Get-AgentPathComparison))){Remove-Item -LiteralPath $full -Recurse -Force}
}
