#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
if (-not ('AgentCli.ProcessRunner' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading.Tasks;
namespace AgentCli {
 public class ProcessResult { public int ExitCode; public string Text; public string Error; }
 public static class ProcessRunner {
  static async Task<string> Read(Stream stream, int budget) {
   using(var output = new MemoryStream()) {
    var buffer = new byte[8192]; int count;
    while((count = await stream.ReadAsync(buffer,0,buffer.Length)) > 0) {
     if(output.Length + count > budget) throw new InvalidDataException("CLI output byte budget exhausted");
     output.Write(buffer,0,count);
    }
    return Encoding.UTF8.GetString(output.ToArray());
   }
  }
  public static ProcessResult Run(string file, string[] arguments, string directory, int timeout, int budget, System.Collections.IDictionary environment) {
   var start = new ProcessStartInfo(file) { WorkingDirectory=directory, UseShellExecute=false, CreateNoWindow=true, RedirectStandardOutput=true, RedirectStandardError=true };
   foreach (string argument in arguments) start.ArgumentList.Add(argument);
   System.Collections.Specialized.StringDictionary vars;
   try { vars=start.EnvironmentVariables; } catch(ArgumentException) {
    vars=start.EnvironmentVariables; vars.Clear();
    foreach(System.Collections.DictionaryEntry entry in Environment.GetEnvironmentVariables()) vars[entry.Key.ToString()]=entry.Value.ToString();
   }
   foreach(System.Collections.DictionaryEntry entry in environment) vars[entry.Key.ToString()]=entry.Value.ToString();
   using(var process = new Process { StartInfo=start }) {
    process.Start(); var watch=Stopwatch.StartNew();
    var output=Read(process.StandardOutput.BaseStream,budget); var error=Read(process.StandardError.BaseStream,budget);
    try {
     while(!process.HasExited || !output.IsCompleted || !error.IsCompleted) {
      if(output.IsFaulted) throw output.Exception.GetBaseException();
      if(error.IsFaulted) throw error.Exception.GetBaseException();
      if(watch.ElapsedMilliseconds >= timeout) throw new TimeoutException("CLI process deadline exhausted");
      System.Threading.Thread.Sleep(10);
     }
     return new ProcessResult { ExitCode=process.ExitCode, Text=output.GetAwaiter().GetResult(), Error=error.GetAwaiter().GetResult() };
    } finally { if(!process.HasExited) { process.Kill(); process.WaitForExit(1000); } }
   }
  }
 }
}
'@
}
function Invoke-SceneCliProcess {
    param([string]$Path,[string[]]$Arguments,[string]$Root,[int]$TimeoutMilliseconds=10000,[int]$MaxBytes=1048576,[hashtable]$Environment=@{})
    $envs=@{ GIT_OPTIONAL_LOCKS='0'; UNITY_NO_CLI_INVOKED_TELEMETRY='1'; UNITY_NO_UPDATE_CHECK='1'; UNITY_NO_CRASH_REPORT='1' }
    foreach($key in $Environment.Keys){$envs[$key]=$Environment[$key]}
    [AgentCli.ProcessRunner]::Run($Path,$Arguments,$Root,[Math]::Max(1,$TimeoutMilliseconds),$MaxBytes,$envs)
}
function Get-SceneCliContract { Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '../references/unity-cli-dependency.json') | ConvertFrom-Json }
function Compare-SceneCliVersion {
    param([string]$Left,[string]$Right)
    $pattern='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$'
    $a=[regex]::Match($Left,$pattern);$b=[regex]::Match($Right,$pattern)
    if(-not $a.Success -or -not $b.Success){throw 'Invalid CLI SemVer'}
    foreach($match in @($a,$b)){foreach($part in $match.Groups[4].Value.Split('.')){if($part -match '^0[0-9]+$'){throw 'Invalid CLI SemVer'}}}
    for($i=1;$i -le 3;$i++){ $n=([decimal]$a.Groups[$i].Value).CompareTo([decimal]$b.Groups[$i].Value);if($n){return $n} }
    $ap=$a.Groups[4].Value;$bp=$b.Groups[4].Value
    if(-not $ap -and -not $bp){return 0};if(-not $ap){return 1};if(-not $bp){return -1}
    $aa=$ap.Split('.');$bb=$bp.Split('.')
    for($i=0;$i -lt [Math]::Min($aa.Length,$bb.Length);$i++){
        $an=$aa[$i] -match '^[0-9]+$';$bn=$bb[$i] -match '^[0-9]+$'
        if($an -and $bn){$n=([decimal]$aa[$i]).CompareTo([decimal]$bb[$i])}
        elseif($an -ne $bn){$n=if($an){-1}else{1}}else{$n=[string]::CompareOrdinal($aa[$i],$bb[$i])}
        if($n){return $n}
    };return $aa.Length.CompareTo($bb.Length)
}
function Get-SceneCliVersionClass {
    param([string]$Version,$Contract=(Get-SceneCliContract))
    if(-not $Version){return 'unavailable'}
    try { $comparison=Compare-SceneCliVersion $Version ($Contract.probeAfterVersion ?? $Contract.requiredVersion) } catch {return 'unsupported'}
    if($Version -in @($Contract.testedVersions)){return 'tested'}
    if($comparison -gt 0){return 'newerUntested'}
    return 'unsupported'
}
function New-SceneCliState {
    param([string]$Root,[string]$UnityCliPath,[int]$TimeoutMilliseconds=10000)
    $r=[pscustomobject]@{Path=$null;Version=$null;Classification='unavailable';Operations=@{};OperationStates=@{};Warnings=@();Notifications=@();ManifestPaths=$null}
    try {
        if($UnityCliPath){$path=$UnityCliPath}else{
            $paths=@(Get-Command $(if ($IsWindows) { 'unity.exe' } else { 'unity' }) -CommandType Application -All -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -Unique)
            if($paths.Count -gt 1){throw 'Multiple Unity CLI executables; pass UnityCliPath'}
            $path=if($paths.Count){$paths[0]}else{$null}
        }
        if(-not $path){$r.Warnings+='Unity CLI unavailable; bridge and offline analysis remain available.';return $r}
        $run=Invoke-SceneCliProcess $path @('--version') $Root $TimeoutMilliseconds
        if($run.ExitCode -ne 0){throw 'CLI version check failed'}
        $r.Version=$run.Text.Trim();$r.Classification=Get-SceneCliVersionClass $r.Version
        if($r.Classification -in @('tested','newerUntested')){$r.Path=$path}else{$r.Warnings+='Unsupported CLI version; using offline analysis.'}
        if($r.Classification -eq 'newerUntested'){$r.Warnings+='Untested CLI: only declared operations are probed and responses are validated individually.'}
    }catch{$r.Warnings+=$_.Exception.Message};return $r
}
function Test-SceneCliOperation {
    param($Cli,[string]$Operation,[string]$Root,[int]$TimeoutMilliseconds=10000)
    if($Cli.Operations.ContainsKey($Operation)){return $Cli.Operations[$Operation]}
    $spec=(Get-SceneCliContract).operations.PSObject.Properties[$Operation]
    $ok=$false
    try {
        if(-not $Cli.Path -or -not $spec){throw 'Operation is not declared or CLI unavailable'}
        foreach($block in @((Get-SceneCliContract).blockedOperations)){
            if($block.operation -eq $Operation -and $Cli.Version -in @($block.versions)){throw 'Operation blocked for this release'}
        }
        if($Cli.ManifestPaths.Count -gt 0 -and (@($spec.Value.command) -join ' ') -notin $Cli.ManifestPaths){throw 'Operation absent from machine manifest'}
        $args=@($spec.Value.command)+@('--help')
        $run=Invoke-SceneCliProcess $Cli.Path $args $Root $TimeoutMilliseconds
        $command=(@($spec.Value.command) -join ' ')
        if($run.ExitCode -ne 0 -or $run.Text -notmatch ('(?m)^Usage: unity '+[regex]::Escape($command)+'(?:[| \[])')){throw 'Exact command help unavailable'}
        foreach($flag in @($spec.Value.flags)){if($run.Text -notmatch ([regex]::Escape($flag)+'(?:[ ,=<\r\n]|$)')){throw "Missing required flag $flag"}}
        $ok=$true
    }catch{$Cli.Warnings+="${Operation}: $($_.Exception.Message)"}
    $Cli.Operations[$Operation]=$ok;$Cli.OperationStates[$Operation]=if($ok){'available'}else{'unsupported'};return $ok
}
function Read-SceneCliEnvelope {
    param($Run,$Cli,[string]$Operation)
    try {
        $p=$Run.Text | ConvertFrom-Json
        if($p.success -isnot [bool]){throw 'Incompatible CLI envelope'}
        if($Run.ExitCode -ne 0 -or -not $p.success -or @($p.errors | Where-Object {$null -ne $_}).Count -gt 0){$Cli.OperationStates[$Operation]='failed';throw 'CLI operation failed'}
        if($null -eq $p.data){throw 'Incompatible CLI data'}
        $Cli.Warnings+=@($p.warnings | Where-Object {$null -ne $_})
        $Cli.Notifications+=@($p.notifications | Where-Object { $null -ne $_ })
        return $p.data
    }catch{if($Cli.OperationStates[$Operation] -ne 'failed'){$Cli.OperationStates[$Operation]='incompatible'};throw}
}
function Initialize-SceneCliManifest {
    param($Cli,[string]$Root,[int]$TimeoutMilliseconds=10000)
    if(-not $Cli.Path -or $null -ne $Cli.ManifestPaths){return}
    $Cli.ManifestPaths=@()
    $watch=[Diagnostics.Stopwatch]::StartNew()
    try {
        if(-not (Test-SceneCliOperation $Cli 'commands' $Root $TimeoutMilliseconds)){return}
        $remaining=$TimeoutMilliseconds-[int]$watch.ElapsedMilliseconds
        if($remaining -le 0){throw 'Discovery deadline exhausted'}
        if(Test-SceneCliOperation $Cli 'search' $Root $remaining){
            $remaining=$TimeoutMilliseconds-[int]$watch.ElapsedMilliseconds;if($remaining -le 0){throw 'Discovery deadline exhausted'}
            $d=Read-SceneCliEnvelope (Invoke-SceneCliProcess $Cli.Path @('commands','--grep','^vcs(?: |$)','--format','json','--non-interactive') $Root $remaining) $Cli 'search'
            if($d.matches -isnot [array]){throw 'Incompatible command search manifest'}
            $Cli.ManifestPaths=@('commands')+@($d.matches | Where-Object {$_.kind -eq 'command'} | ForEach-Object {$_.name})
            $Cli.OperationStates['search']='validated';return
        }
        $remaining=$TimeoutMilliseconds-[int]$watch.ElapsedMilliseconds;if($remaining -le 0){throw 'Discovery deadline exhausted'}
        $d=Read-SceneCliEnvelope (Invoke-SceneCliProcess $Cli.Path @('commands','--format','json','--non-interactive') $Root $remaining) $Cli 'commands'
        if($d.commands -isnot [array]){throw 'Incompatible command manifest'}
        function Paths($entries,[string]$prefix){foreach($entry in $entries){if($entry.name -isnot [string]){throw 'Invalid manifest command name'};$name=($prefix+' '+$entry.name).Trim();$name;Paths $entry.subcommands $name}}
        $Cli.ManifestPaths=@(Paths $d.commands '')
        $Cli.OperationStates['commands']='validated'
    }catch{$Cli.Warnings+='Machine discovery unavailable; exact help probes used. '+$_.Exception.Message}
}
function Assert-SceneCliVcsData {
    param($Data,[string]$Operation)
    if($Operation -eq 'diff'){
        if($Data.changes -isnot [array]){throw 'CLI diff requires an explicit changes array'}
        if($null -ne $Data.PSObject.Properties['valuesTruncated'] -and $Data.valuesTruncated -isnot [bool]){throw 'Invalid CLI aggregate truncation flag'}
        $pairs=@{};$reverse=@{}
        foreach($change in $Data.changes){
            if($null -ne $change.PSObject.Properties['values'] -and $change.values -isnot [array]){throw 'Invalid CLI value collection'}
            foreach($value in $change.values){if($null -ne $value.PSObject.Properties['truncated'] -and $value.truncated -isnot [bool]){throw 'Invalid CLI value truncation flag'}}
            if(-not $change.object -or [string]$change.object.anchor -notmatch '^-?[0-9]+$' -or [string]$change.object.classId -notmatch '^[0-9]+$'){throw 'Invalid CLI object identity'}
            if($change.change -notin @('added','removed','changed') -or $change.confidence -isnot [string]){throw 'Invalid CLI change record'}
            foreach($identity in @($change.fromObject,$change.toObject) | Where-Object {$null -ne $_}){if([string]$identity.anchor -notmatch '^-?[0-9]+$' -or [string]$identity.classId -notmatch '^[0-9]+$'){throw 'Invalid paired CLI identity'}}
            if(($null -ne $change.fromObject) -ne ($null -ne $change.toObject)){throw 'Incomplete paired CLI identity'}
            if($change.fromObject){
                $from=[string]$change.fromObject.classId+':'+[string]$change.fromObject.anchor;$to=[string]$change.toObject.classId+':'+[string]$change.toObject.anchor
                if($change.fromObject.classId -ne $change.toObject.classId -or ($pairs.ContainsKey($from) -and $pairs[$from] -cne $to) -or ($reverse.ContainsKey($to) -and $reverse[$to] -cne $from)){throw 'Conflicting CLI identity mapping'}
                $pairs[$from]=$to;$reverse[$to]=$from
            }
        }
    }elseif($Operation -eq 'conflicts'){
        if($Data.files -isnot [array] -and $Data.conflicts -isnot [array]){throw 'CLI conflicts requires an explicit inventory'}
        foreach($entry in @($Data.files)+@($Data.conflicts)){if($null -eq $entry){continue};if($entry.path -isnot [string] -and $entry.assetPath -isnot [string]){throw 'Invalid conflict path'};if($null -ne $entry.mergeEligible -and $entry.mergeEligible -isnot [bool]){throw 'Invalid merge eligibility'}}
    }else{
        if($null -ne $Data.PSObject.Properties['mergeEligible'] -and $Data.mergeEligible -isnot [bool]){throw 'Invalid CLI explain eligibility'}
        if($Data.path -isnot [string] -or $Data.findings -isnot [array] -or $Data.outcome -isnot [string]){throw 'CLI explain requires path, outcome and findings'}
    }
}
function Find-SceneCliCommands {
    param($Cli,[string]$Root,[string]$Pattern,[int]$TimeoutMilliseconds=10000)
    if($Pattern.Length -gt 128){throw 'CommandSearch exceeds 128 characters'}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    function Remaining { $left=$TimeoutMilliseconds-[int]$watch.ElapsedMilliseconds;if($left -le 0){throw 'Command discovery deadline exhausted'};return $left }
    if(Test-SceneCliOperation $Cli 'search' $Root $TimeoutMilliseconds){
        $d=Read-SceneCliEnvelope (Invoke-SceneCliProcess $Cli.Path @('commands','--grep',$Pattern,'--format','json','--non-interactive') $Root (Remaining)) $Cli 'search'
        if($d.matches -isnot [array]){throw 'Invalid command search response'}
        return @($d.matches | Select-Object -First 50 kind,name,description,installed)
    }
    if(-not (Test-SceneCliOperation $Cli 'commands' $Root (Remaining))){return @()}
    $d=Read-SceneCliEnvelope (Invoke-SceneCliProcess $Cli.Path @('commands','--format','json','--non-interactive') $Root (Remaining)) $Cli 'commands'
    if($d.commands -isnot [array]){throw 'Invalid command manifest'}
    function Walk($entries,[string]$prefix){foreach($entry in $entries){$name=($prefix+' '+$entry.name).Trim();if(($name+' '+$entry.description) -match $Pattern){[pscustomobject]@{kind='command';name=$name;description=$entry.description}};Walk $entry.subcommands $name}}
    @(Walk $d.commands '' | Select-Object -First 50)
}
function Invoke-SceneCliDiagnostics {
    param([string]$Root,[string]$UnityCliPath,[int]$TimeoutSeconds=30,[switch]$WaitUntilReady,[switch]$ReadConsoleErrors,[string]$CommandSearch,[int]$ExpectedEditorProcessId=0,[switch]$ReadinessOnly)
    $watch=[Diagnostics.Stopwatch]::StartNew()
    function Budget { $remaining=$TimeoutSeconds*1000-[int]$watch.ElapsedMilliseconds;if($remaining -le 0){throw 'CLI recovery budget exhausted'};return $remaining }
    $r=[ordered]@{version=$null;classification='unavailable';operationStates=@{};pipelineVisible=$false;editor=$null;ready=$false;blockedBy=$null;errorCategory=$null;statusErrors=@();console=$null;commands=@();errors=@();warnings=@();notifications=@();durationMs=0;truncated=$false}
    function Record-StatusErrors($p) {
        foreach($errorItem in @($p.errors | Where-Object {$null -ne $_} | Select-Object -First ([Math]::Max(0,16-$r.statusErrors.Count)))){
            $code=if($errorItem.code -is [string]){$errorItem.code.Substring(0,[Math]::Min(128,$errorItem.code.Length))}else{$null}
            $message=if($errorItem.message -is [string]){$errorItem.message.Substring(0,[Math]::Min(512,$errorItem.message.Length))}elseif($errorItem -is [string]){$errorItem.Substring(0,[Math]::Min(512,$errorItem.Length))}else{$null}
            $r.statusErrors+=@([pscustomobject]@{code=$code;message=$message})
            if($message){$r.errors+=$message}
        }
    }
    function Assert-NoBlockingDialog($p,$editor) {
        # The code identifies a dialog; optional details never establish identity or readiness.
        if($ExpectedEditorProcessId -gt 0 -and @($p.errors | Where-Object {$_.code -ceq 'STATUS_BLOCKED_BY_DIALOG'}).Count -gt 0){
            $details=$editor.blockedBy
            if($details -is [pscustomobject]){
                $level=if($details.level -is [string]){$details.level.Substring(0,[Math]::Min(128,$details.level.Length))}elseif($details.level -is [int] -or $details.level -is [long]){$details.level}else{$null}
                $title=if($details.title -is [string]){$details.title.Substring(0,[Math]::Min(512,$details.title.Length))}else{$null}
                if($null -ne $level -or $null -ne $title){$r.blockedBy=[pscustomobject]@{level=$level;title=$title}}
            }
            $r.errorCategory='editor_blocked_by_dialog'
            $dialog=if($r.blockedBy.title){$r.blockedBy.title}else{'the blocking dialog (title unavailable)'}
            throw "editor_blocked_by_dialog: Resolve $dialog in the Unity Editor, then make a fresh request."
        }
    }
    $cli=$null;$activeOperation=$null
    try {
        $cli=New-SceneCliState $Root $UnityCliPath (Budget);$r.version=$cli.Version;$r.classification=$cli.Classification
        if(-not $cli.Path){throw 'CLI unavailable or version unsupported'}
        if($CommandSearch){$r.commands=@(Find-SceneCliCommands $cli $Root $CommandSearch (Budget))}
        if(-not (Test-SceneCliOperation $cli 'status' $Root (Budget))){throw 'CLI status unavailable'}
        $args=@('status','--project-path',$Root,'--format','json','--non-interactive')
        $activeOperation='status'
        $run=Invoke-SceneCliProcess $cli.Path $args $Root (Budget)
        $p=$run.Text | ConvertFrom-Json
        $statusFailed=$run.ExitCode -ne 0 -or $p.success -ne $true -or @($p.errors | Where-Object {$null -ne $_}).Count -gt 0
        Record-StatusErrors $p
        $r.warnings+=@($p.warnings | Where-Object {$null -ne $_});$r.notifications+=@($p.notifications | Where-Object {$null -ne $_})
        # No-instances and load-pending results may contain useful instances; never treat them as success.
        if($p.success -isnot [bool] -or $p.data.instances -isnot [array]){throw 'Incompatible CLI status response'}
        $normalized=ConvertTo-AgentFullPath $Root
        $instances=@($p.data.instances | Where-Object {
            $_.project -and (Test-AgentPathEqual ([string]$_.project) $normalized) -and
            (-not $_.role -or $_.role -notmatch 'virtual|player') -and -not $_.vpId
        })
        if($instances.Count -ne 1){throw 'No unique exact-project main Editor visible through Pipeline'}
        $editor=$instances[0];if([string]$editor.pid -notmatch '^[1-9][0-9]*$' -or -not $editor.state){throw 'Invalid Editor identity/state'}
        if($ExpectedEditorProcessId -gt 0 -and $editor.pid -ne $ExpectedEditorProcessId){throw 'CLI returned a different Editor PID'}
        $r.pipelineVisible=$true;$r.editor=$editor
        $cli.OperationStates['status']=if($statusFailed){'failed'}else{'validated'}
        Assert-NoBlockingDialog $p $editor
        if($WaitUntilReady -and $editor.state -ne 'ready' -and (Test-SceneCliOperation $cli 'wait' $Root (Budget))){
            $seconds=[Math]::Max(1,[Math]::Floor((Budget)/1000))
            $waitArgs=$args+@('--until-ready','--timeout',[string]$seconds)
            if($editor.port){$waitArgs+=@('--port',[string]$editor.port)}
            $activeOperation='wait'
            $waitRun=Invoke-SceneCliProcess $cli.Path $waitArgs $Root (Budget)
            $waitStatus=$waitRun.Text | ConvertFrom-Json
            Record-StatusErrors $waitStatus
            $r.warnings+=@($waitStatus.warnings | Where-Object {$null -ne $_});$r.notifications+=@($waitStatus.notifications | Where-Object {$null -ne $_})
            if($waitStatus.success -isnot [bool] -or $waitStatus.data.instances -isnot [array]){throw 'Incompatible CLI wait response'}
            $matching=@($waitStatus.data.instances | Where-Object {$_.project -and (Test-AgentPathEqual ([string]$_.project) $normalized) -and -not $_.vpId -and (-not $_.role -or $_.role -notmatch 'virtual|player')})
            if($matching.Count -ne 1 -or $matching[0].pid -ne $editor.pid){throw 'Wait returned a different Editor'}
            $editor=$matching[0];$r.editor=$editor
            $waitFailed=$waitRun.ExitCode -ne 0 -or -not $waitStatus.success -or @($waitStatus.errors | Where-Object {$null -ne $_}).Count -gt 0
            $cli.OperationStates['wait']=if($waitFailed){'failed'}else{'validated'}
            Assert-NoBlockingDialog $waitStatus $editor
            if($waitFailed){throw 'CLI readiness wait failed'}
        }
        $r.ready=-not $statusFailed -and $editor.state -eq 'ready'
        if($matching -and $editor.state -eq 'ready'){$r.ready=$true}
        if($r.ready -and -not $ReadinessOnly -and (Test-SceneCliOperation $cli 'editorCommands' $Root (Budget))){
            $base=@('command','--project-path',$Root,'--format','json','--non-interactive')
            $activeOperation='editorCommands'
            $run=Invoke-SceneCliProcess $cli.Path ($base+@('--detail','full','--query','console','--limit','20')) $Root (Budget)
            $listing=$run.Text | ConvertFrom-Json
            # CLI 1.1's grouped commands return JSON directly rather than an envelope.
            $grouped=$run.ExitCode -eq 0 -and $null -eq $listing.PSObject.Properties['success'] -and -not $listing.errors -and $listing.commands -is [array]
            $catalog=if($grouped){$listing}else{Read-SceneCliEnvelope $run $cli 'editorCommands'}
            $commands=if($catalog.commands -is [array]){$catalog.commands}elseif($catalog -is [array]){$catalog}else{throw 'Incompatible Editor command catalog'}
            $cli.OperationStates['editorCommands']='validated'
            $contract=Get-SceneCliContract
            foreach($name in @('console_status','console')){
                if($name -eq 'console' -and -not $ReadConsoleErrors){continue}
                if($name -notin @($contract.editorCommandAllowlist)){continue}
                if($grouped){
                    $command=$contract.groupedEditorCommands.$name
                    $entry=@($commands | Where-Object {$_.command -ceq $command})
                    if($entry.Count -ne 1 -or $entry[0].readOnly -isnot [bool] -or -not $entry[0].readOnly){continue}
                }else{
                    $entry=@($commands | Where-Object {$_.name -ceq $name})
                    if($entry.Count -ne 1){continue}
                }
                if($name -eq 'console'){
                    $names=@($entry[0].parameters | ForEach-Object {$_.name})
                    if('tail' -notin $names -or 'level' -notin $names){continue}
                }
                $activeOperation=$name;$cli.OperationStates[$name]='available'
                $timeout=@('--timeout',[string][Math]::Max(1,[Math]::Floor((Budget)/1000)))
                $call=if($grouped){$base+$timeout+$command.Split(' ')}else{@('command',$name)+$base[1..($base.Length-1)]+$timeout}
                if($name -eq 'console'){$call+=@('--','--tail','20','--level','error')}
                $run=Invoke-SceneCliProcess $cli.Path $call $Root (Budget)
                if($grouped){
                    if($run.ExitCode -ne 0){$cli.OperationStates[$name]='failed';throw 'CLI console operation failed'}
                    $data=$run.Text | ConvertFrom-Json
                    if($null -ne $data.PSObject.Properties['success'] -or $data.errors){throw 'Incompatible grouped console response'}
                }else{$data=Read-SceneCliEnvelope $run $cli $name}
                $result=if($null -ne $data.PSObject.Properties['result']){$data.result}else{$data}
                if($result.entries -isnot [array] -or $result.dropped -isnot [bool] -or $result.reset -isnot [bool]){throw 'Incompatible console collection/coverage'}
                foreach($field in @('error','warn','log')){if($result.counts.$field -isnot [int] -and $result.counts.$field -isnot [long]){throw 'Incompatible buffer counts'};if($result.counts.$field -lt 0){throw 'Negative console count'}}
                $truth=$result.groundTruth
                if($null -ne $truth){
                    if($truth.compilationFailed -isnot [bool] -or $truth.compiling -isnot [bool] -or $truth.ageMs -lt 0){throw 'Incompatible console ground truth'}
                    foreach($field in @('consoleErrors','consoleWarnings','consoleLogs','ageMs')){if($truth.$field -isnot [int] -and $truth.$field -isnot [long]){throw 'Incompatible ground-truth counts/age'};if($truth.$field -lt 0){throw 'Negative ground-truth count'}}
                    $truth=[ordered]@{compilationFailed=$truth.compilationFailed;compiling=$truth.compiling;ageMs=$truth.ageMs;consoleErrors=$truth.consoleErrors;consoleWarnings=$truth.consoleWarnings;consoleLogs=$truth.consoleLogs}
                }
                $data=[ordered]@{counts=$result.counts;groundTruth=$truth;dropped=$result.dropped;reset=$result.reset}
                if($name -eq 'console'){
                    foreach($entry in $result.entries){if($entry.level -cne 'error' -or $entry.message -isnot [string]){throw 'Incompatible console error entry'}}
                    $data.entries=@($result.entries | Select-Object -Last 20 seq,timestampUtc,level,logType,message,stackTrace)
                    $data.truncated=$result.entries.Count -gt 20
                }
                # Console output is supplemental and never establishes exporter freshness.
                if($null -eq $r.console){$r.console=[ordered]@{}}
                $r.console[$name]=$data;$cli.OperationStates[$name]='validated'
            }
        }
    }catch{if($cli -and $activeOperation -and $cli.OperationStates[$activeOperation] -in @('available','validated')){$cli.OperationStates[$activeOperation]='incompatible'};$r.errors+=$_.Exception.Message}
    finally {
        $r.durationMs=[int]$watch.ElapsedMilliseconds
        if($cli){$r.operationStates=$cli.OperationStates;$r.warnings+=@($cli.Warnings);$r.notifications+=@($cli.Notifications)}
    }
    $json=$r | ConvertTo-Json -Depth 20 -Compress
    if([Text.Encoding]::UTF8.GetByteCount($json) -gt 16384){
        $r.console=$null;$r.commands=@();$r.editor=if($r.editor){[ordered]@{pid=$r.editor.pid;state=$r.editor.state;project=$Root}}else{$null}
        $r.statusErrors=@($r.statusErrors | Select-Object -First 4 | ForEach-Object {
            [pscustomobject]@{code=if($_.code){$_.code.Substring(0,[Math]::Min(64,$_.code.Length))}else{$null};message=if($_.message){$_.message.Substring(0,[Math]::Min(128,$_.message.Length))}else{$null}}
        })
        $r.errors=@('CLI diagnostics exceeded output budget');$r.warnings=@();$r.notifications=@();$r.truncated=$true
    }
    [pscustomobject]$r
}
Export-ModuleMember -Function *
