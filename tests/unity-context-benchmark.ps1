#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$helpers=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $helpers 'unity-context-benchmark.psm1') -Force -DisableNameChecking
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('usc-benchmark-tests-'+[guid]::NewGuid().ToString('N'))
$assertions=0
function Check($Condition,$Message) { $script:assertions++;if (-not $Condition) { throw $Message } }
try {
    foreach ($name in @('Assets','Packages','ProjectSettings')) { [void][IO.Directory]::CreateDirectory((Join-Path $fixture $name)) }
    $yaml=@'
%YAML 1.1
%TAG !u! tag:unity3d.com,2011:
--- !u!1 &1
GameObject:
  m_Name: Root
--- !u!4 &2
Transform:
  m_GameObject: {fileID: 1}
  m_Father: {fileID: 0}
--- !u!1 &3
GameObject:
  m_Name: Child
--- !u!4 &4
Transform:
  m_GameObject: {fileID: 3}
  m_Father: {fileID: 2}
--- !u!114 &5
MonoBehaviour:
  m_GameObject: {fileID: 3}
  count: 7
  target: {fileID: 1}
  clicked:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 1}
        m_MethodName: Start
        m_Mode: 1
'@
    $asset=Join-Path $fixture 'Assets/Main.unity';[IO.File]::WriteAllText($asset,$yaml)
    & git -C $fixture init -q
    & git -C $fixture -c user.name=Fixture -c user.email=fixture@invalid add .
    & git -C $fixture -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
    $before=Get-BenchmarkProjectState $fixture
    $manifest=New-BenchmarkManifest $fixture 9
    Check ($manifest.tasks.Count -eq 3) 'All three categories selected'
    Assert-BenchmarkManifest $manifest $fixture
    $again=New-BenchmarkManifest $fixture 9
    Check (($manifest.tasks | ConvertTo-Json -Depth 20 -Compress) -ceq ($again.tasks | ConvertTo-Json -Depth 20 -Compress)) 'Selection repeatable'
    Check ((Get-BenchmarkStateFingerprint $before) -eq (Get-BenchmarkStateFingerprint (Get-BenchmarkProjectState $fixture))) 'Preparation preserves project and Git'
    $unnamed=Join-Path $fixture 'Assets/Unnamed.asset'
    [IO.File]::WriteAllText($unnamed,([string][char]0xFEFF+"--- !u!1 &99`nGameObject:`n  m_Name: ''`n"))
    Check ((New-BenchmarkManifest $fixture 9).tasks.Count -eq 3) 'Unnamed BOM-bearing assets do not interrupt task selection'
    Remove-Item -LiteralPath $unnamed
    foreach ($task in $manifest.tasks) {
        $answer=@{taskId=$task.id;assetPath=$task.assetPath;objectPath=$task.objectPath;component=$task.component;fieldPath=$task.fieldPath;source='saved';evidence=($task.evidenceFragments -join "`n")}
        foreach ($key in $task.expected.Keys) { $answer[$key]=$task.expected[$key] }
        Check ((Test-BenchmarkAnswer $task $answer) -eq 'correct') 'Known answer grades correct'
        $relevant=switch ($task.category) {scalar{@('fileID','value')}reference{@('fileID','targetFileID','targetObjectPath')}event{@('fileID','targetFileID','targetObjectPath','method')}}
        foreach ($key in $task.expected.Keys | Where-Object { $_ -notin $relevant }) { $answer[$key]='extra information' }
        Check ((Test-BenchmarkAnswer $task $answer) -eq 'correct') 'Unused answer fields do not invalidate correct facts'
        foreach ($key in $task.expected.Keys | Where-Object { $_ -notin $relevant }) { $answer.Remove($key) }
        Check ((Test-BenchmarkAnswer $task $answer) -eq 'correct') 'Unused answer fields may be absent'
        foreach ($key in $relevant) {
            $original=$answer[$key];$answer[$key]='wrong'
            Check ((Test-BenchmarkAnswer $task $answer) -eq 'incorrect') "Incorrect applicable field $key is rejected"
            $answer.Remove($key)
            Check ((Test-BenchmarkAnswer $task $answer) -eq 'incomplete') "Missing applicable field $key is rejected"
            $answer[$key]=$original
        }
        if ($task.category -eq 'reference') {
            foreach ($value in @($task.expected.targetFileID,('{fileID: '+$task.expected.targetFileID+'}'))) {
                $answer.value=$value
                Check ((Test-BenchmarkAnswer $task $answer) -eq 'correct') 'Reference regression: redundant scalar or serialized reference value is accepted'
            }
        }
        $answer.source='live';Check ((Test-BenchmarkAnswer $task $answer) -eq 'incorrect') 'Live source rejected'
        $answer.source='saved';$answer.evidence='';Check ((Test-BenchmarkAnswer $task $answer) -eq 'incomplete') 'Missing evidence rejected'
        $answer.Remove('fileID');Check ((Test-BenchmarkAnswer $task $answer) -eq 'incomplete') 'Missing identity rejected'
    }
    [IO.File]::AppendAllText($asset,"`n# changed")
    $rejected=$false;try { Assert-BenchmarkManifest $manifest $fixture } catch { $rejected=$true }
    Check $rejected 'Replay rejects changed source'
    [IO.File]::WriteAllText($asset,$yaml)
    Check ((Get-BenchmarkSavings 100 150) -eq -50) 'Negative savings preserved'
    Check ($null -eq (Get-BenchmarkSavings 0 20)) 'Zero baseline has no percentage'
    Check ((Get-BenchmarkDistribution @(4,2,3,1)).median -eq 2.5) 'Even median'
    Check ((Get-BenchmarkDistribution @()).count -eq 0) 'Empty distribution'
    $log=Join-Path $fixture 'events.jsonl'
    @(
        @{type='item.completed';item=@{type='command_execution';command='rg count Assets/Main.unity';aggregated_output='7'}},
        @{type='turn.completed';usage=@{input_tokens=100;cached_input_tokens=80;output_tokens=20;reasoning_output_tokens=10}}
    ) | ForEach-Object { $_ | ConvertTo-Json -Depth 10 -Compress } | Set-Content -LiteralPath $log
    $telemetry=Get-BenchmarkTelemetry $log @('forbidden')
    Check ($telemetry.usage.input_tokens -eq 100 -and $telemetry.usage.cached_input_tokens -eq 80 -and -not $telemetry.telemetryFailed) 'Usage keeps cached tokens separate'
    Check ($telemetry.toolCalls -eq 1) 'Tool count'
    $violation=@{type='item.completed';item=@{type='command_execution';command='Get-Content C:\forbidden\manifest.json'}} | ConvertTo-Json -Depth 10 -Compress
    Add-Content -LiteralPath $log -Value $violation
    Check ((Get-BenchmarkTelemetry $log @('C:/forbidden')).violations.Count -eq 1) 'Excluded path audit'
    Add-Content -LiteralPath $log -Value '{"type":"item.completed","item":{"type":"mcp_tool_call"}}'
    Check ((Get-BenchmarkTelemetry $log @()).violations.Count -eq 1) 'MCP audit'
    @{type='item.completed';item=@{type='file_change';changes=@(@{path='analysis.ps1';kind='add'})}} | ConvertTo-Json -Depth 10 -Compress | Set-Content -LiteralPath $log
    Check ((Get-BenchmarkTelemetry $log @() -WorkspacePath $fixture).violations.Count -eq 0) 'Scratch analysis scripts may be written with apply_patch'
    @{type='item.completed';item=@{type='file_change';changes=@(@{path='../outside.ps1';kind='add'})}} | ConvertTo-Json -Depth 10 -Compress | Set-Content -LiteralPath $log
    Check ((Get-BenchmarkTelemetry $log @() -WorkspacePath $fixture).violations.Count -eq 1) 'apply_patch outside scratch is invalid'
    [IO.File]::WriteAllText($log,'not json')
    Check (Get-BenchmarkTelemetry $log @()).telemetryFailed 'Malformed telemetry is not estimated'
    $state=@{config=@{mcp_servers=@{server=@{enabled=$true}};plugins=@{'test@marketplace'=@{enabled=$true}}};skills=@(@{path=(Join-Path $fixture 'other/SKILL.md')})}
    $baseline=New-BenchmarkOverrides $state (Join-Path $fixture 'skill') $false 'test-model' 'medium'
    $skill=New-BenchmarkOverrides $state (Join-Path $fixture 'skill') $true 'test-model' 'medium'
    Check (($baseline -join ' ') -match 'enabled=false' -and ($baseline -join ' ') -match 'features.apps=false') 'Excluded integrations disabled'
    Check ($baseline -contains 'mcp_servers.server.enabled=false' -and $baseline -contains 'plugins.test@marketplace.enabled=false') 'Integration names use Codex dotted-key syntax without literal quotes'
    $unsupported=@{config=@{mcp_servers=@{'server.with.dots'=@{enabled=$true}};plugins=@{}};skills=@()}
    $rejected=$false;try { $null=New-BenchmarkOverrides $unsupported (Join-Path $fixture 'skill') $false 'test-model' 'medium' } catch { $rejected=$true }
    Check $rejected 'Unsafe dotted integration keys fail before execution'
    Check (($baseline -join ' ').Replace('enabled=false}', 'enabled=true}') -eq ($skill -join ' ').Replace('enabled=false}', 'enabled=true}')) 'Conditions differ only in skill setting'
    $fake=Join-Path $fixture 'fake-codex.ps1'
    [IO.File]::WriteAllText($fake,@'
if ($args -contains '--no-read') { Start-Sleep -Seconds 30;exit 0 }
$prompt=[Console]::In.ReadToEnd()
if ($prompt -eq 'timeout') { Start-Sleep -Seconds 30;exit 0 }
if ($prompt -eq 'cancel') { [IO.File]::WriteAllText((Join-Path (Get-Location) 'worker.pid'),[string]$PID);Start-Sleep -Seconds 30;exit 0 }
if ($prompt -eq 'fail') { exit 4 }
'{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":80,"output_tokens":20}}'
'@)
    $shell=(Get-Process -Id $PID).Path
    $out=Join-Path $fixture 'worker.jsonl';$err=Join-Path $fixture 'worker.err'
    $run=Invoke-BenchmarkWorker $fake @() $fixture 'ok' $out $err 5
    Check ($run.executionStatus -eq 'completed') 'Worker succeeds with piped prompt'
    $originalInputEncoding=[Console]::InputEncoding
    try {
        [Console]::InputEncoding=[Text.Encoding]::UTF8
        $encodingProcess=New-BenchmarkProcess $fake @() $fixture
        Check ($encodingProcess.StandardInput.Encoding.GetPreamble().Length -eq 0) 'Protocol input has no BOM even after Unity helper encoding changes'
    } finally { Stop-BenchmarkProcess $encodingProcess;[Console]::InputEncoding=$originalInputEncoding }
    Check (-not (Get-BenchmarkTelemetry $out @()).telemetryFailed) 'Worker telemetry collected'
    $run=Invoke-BenchmarkWorker $fake @() $fixture 'fail' $out $err 5
    Check ($run.executionStatus -eq 'executionFailure' -and $run.exitCode -eq 4) 'Exit failure retained'
    $run=Invoke-BenchmarkWorker $fake @() $fixture 'timeout' $out $err 1
    Check ($run.executionStatus -eq 'timeout' -and $run.elapsedMs -lt 5000) 'Timeout terminates owned worker'
    $run=Invoke-BenchmarkWorker $fake @('--no-read') $fixture ('x'*1048576) $out $err 1
    Check ($run.executionStatus -eq 'timeout' -and $run.elapsedMs -lt 5000) 'Blocked prompt input cannot bypass worker deadline'
    $pipeline=[PowerShell]::Create()
    try {
        $null=$pipeline.AddCommand('Import-Module').AddParameter('Name',(Join-Path $helpers 'unity-context-benchmark.psm1')).AddStatement()
        $null=$pipeline.AddCommand('Invoke-BenchmarkWorker').AddParameter('Executable',$fake).AddParameter('Arguments',([string[]]@())).AddParameter('Directory',$fixture).AddParameter('Prompt','cancel').AddParameter('LogPath',$out).AddParameter('ErrorPath',$err).AddParameter('TimeoutSeconds',30)
        $pending=$pipeline.BeginInvoke();$deadline=[DateTime]::UtcNow.AddSeconds(8)
        while (-not (Test-Path -LiteralPath (Join-Path $fixture 'worker.pid')) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
        Check (Test-Path -LiteralPath (Join-Path $fixture 'worker.pid')) 'Cancellation fixture worker started'
        $childPID=[int][IO.File]::ReadAllText((Join-Path $fixture 'worker.pid'))
        $pipeline.Stop()
        try { $null=$pipeline.EndInvoke($pending) } catch { }
        Check (-not (Get-Process -Id $childPID -ErrorAction SilentlyContinue)) 'Cancellation terminates owned worker'
    } finally { $pipeline.Dispose() }
    $lockPath=Join-Path $fixture 'lock'
    $lock=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try { $blocked=$false;try { $other=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None);$other.Dispose() } catch { $blocked=$true };Check $blocked 'Exclusive project lock rejects concurrent owner' } finally { $lock.Dispose() }
    $reopened=[IO.File]::Open($lockPath,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None);$reopened.Dispose()
    $report=@{status='completed';runs=@();error=$null}
    foreach ($condition in @('baseline','skill')) {
        $report.runs+=@{taskId='scalar';repetition=1;condition=$condition;status='correct';pairValidated=$true;executionStatus='completed';elapsedMs=100;telemetry=@{usage=@{input_tokens=100;cached_input_tokens=80;output_tokens=20}}}
    }
    $report.runs+=@{taskId='scalar';repetition=2;condition='skill';status='incorrect';executionStatus='completed';elapsedMs=100;telemetry=@{usage=@{input_tokens=500;cached_input_tokens=0;output_tokens=20}}}
    Write-BenchmarkReport $fixture $report
    Check ($report.pairs.Count -eq 1 -and $report.tokenSavings.median -eq 0) 'Only successful pairs count; no double cached/reasoning accounting'
    Check (($report.conditionSummary | Where-Object condition -eq 'skill').inputTokens -eq 600) 'Failure usage included in totals'
    $report.runs[0].pairValidated=$false
    Write-BenchmarkReport $fixture $report
    Check ($report.pairs.Count -eq 0) 'Interrupted pair cannot contribute savings before freshness validation'
    $installed=Join-Path $fixture 'installed'
    [void][IO.Directory]::CreateDirectory($installed)
    & (Join-Path $PSScriptRoot '../scripts/install-agent-skill.ps1') -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $installed
    Check (Test-Path -LiteralPath (Join-Path $installed '.agents/skills/unity-scene-context/scripts/invoke-unity-context-benchmark.ps1')) 'Portable installation includes launcher'
    Check (Test-Path -LiteralPath (Join-Path $installed '.agents/skills/unity-scene-context/scripts/unity-context-benchmark.psm1')) 'Portable installation includes companion runtime'
    if ($IsWindows) {
        # Exercise the complete launcher without billing or depending on a local Editor.
        $exporter=Join-Path $fixture 'Assets/Editor/AgentContext'
        [void][IO.Directory]::CreateDirectory($exporter)
        Copy-Item -Path (Join-Path $helpers '../assets/unity/Editor/AgentContext/*.cs') -Destination $exporter
        foreach ($name in @('Requests','Responses','Results')) { [void][IO.Directory]::CreateDirectory((Join-Path $fixture "Library/AgentContext/$name")) }
        Write-BenchmarkJson (Join-Path $fixture 'Library/AgentContext/exporter-ready.json') @{schemaVersion='3.0';projectPath=$fixture;editorProcessId=$PID;editorSessionId='fixture-session';exporterVersion='fixture';unityVersion='fixture'}
        $bridge=Start-Job -ArgumentList $fixture,$PID -ScriptBlock {
            param($root,$editorPID)
            $seen=@{}
            while ($true) {
                foreach ($file in Get-ChildItem -LiteralPath (Join-Path $root 'Library/AgentContext/Requests') -Filter '*.request.json') {
                    if ($seen.ContainsKey($file.Name)) { continue }
                    $request=Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
                    $now=[DateTime]::UtcNow.ToString('o')
                    $output=Join-Path $root "Library/AgentContext/Results/$($request.requestId).editor-status.json"
                    $token=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((@{schemaVersion='3.0';sessionId='fixture-session';editorProcessId=$editorPID;capturedAtUtc=$now;operations=@('editorStatus')} | ConvertTo-Json -Compress)))
                    @{schemaVersion='3.0';editorSessionId='fixture-session';isCompiling=$false;isUpdating=$false;isPlaying=$false;capturedAtUtc=$now;statusToken=$token;capabilities=@{supportedRequestSchemas=@('3.0');operations=@('editorStatus')}} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $output
                    @{schemaVersion='3.0';success=$true;request=$request;projectPath=$root;editorProcessId=$editorPID;editorSessionId='fixture-session';requestedAtUtc=$now;startedAtUtc=$now;completedAtUtc=$now;provenance='live';outputPaths=@($output);counts=@{scanned=1;matched=1;returned=1;omitted=0;hasMore=$false};warnings=@()} | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $root "Library/AgentContext/Responses/$($request.requestId).response.json")
                    $seen[$file.Name]=$true
                }
                Start-Sleep -Milliseconds 30
            }
        }
        $fakeFull=Join-Path $fixture 'fake-full-codex.ps1'
        [IO.File]::WriteAllText($fakeFull,@'
if ($args[0] -eq '--version') { 'codex-cli fixture';exit 0 }
if ($args[0] -eq 'app-server') {
    while ($line=[Console]::ReadLine()) {
        $request=$line|ConvertFrom-Json -AsHashtable
        if (-not $request.ContainsKey('id')) {continue}
        $result=switch ($request.method) {
            'initialize' { @{} }
            'config/read' { @{config=@{model='fixture';model_reasoning_effort='low';mcp_servers=@{};plugins=@{}}} }
            'model/list' { @{data=@(@{model='fixture';isDefault=$true;defaultReasoningEffort='low'})} }
            'account/read' { @{account=@{type='fixture'}} }
            'skills/list' {
                $skill=Join-Path (Get-Location).Path '.agents/skills/unity-scene-context/SKILL.md'
                if (Test-Path -LiteralPath $skill) { @{data=@(@{skills=@(@{name='unity-scene-context';path=$skill;enabled=$true})})} } else { @{data=@(@{skills=@()})} }
            }
            default {throw 'Unexpected RPC'}
        }
        @{id=$request.id;result=$result}|ConvertTo-Json -Depth 20 -Compress
    }
    exit 0
}
$prompt=[Console]::In.ReadToEnd()
$taskId=[regex]::Match($prompt,'Task ID: (\w+)').Groups[1].Value
$value='';$target='';$path='';$method=''
$field=switch($taskId){scalar{'count'}reference{'target'}event{'clicked.m_PersistentCalls.m_Calls[0]'}}
$evidence=switch($taskId){scalar{$value='7';'  count: 7'}reference{$target='1';$path='Root';'  target: {fileID: 1}'}event{$target='1';$path='Root';$method='Start';"m_Target: {fileID: 1}`nm_MethodName: Start"}}
$answer=@{taskId=$taskId;assetPath='Assets/Main.unity';objectPath='Root/Child';component='MonoBehaviour';fieldPath=$field;fileID='5';value=$value;targetFileID=$target;targetObjectPath=$path;method=$method;source='saved';evidence=$evidence}
if ($env:USC_BENCHMARK_TEST_MODE -eq 'incorrect' -and $taskId -eq 'scalar') { $answer.value='wrong' }
if ($env:USC_BENCHMARK_TEST_MODE -eq 'mutation' -and $taskId -eq 'scalar') {
    $root=[regex]::Match($prompt,'Project: ([^\r\n]+)').Groups[1].Value
    [IO.File]::AppendAllText((Join-Path $root 'Assets/Main.unity'),"`n# mutation")
}
$answerIndex=[array]::IndexOf($args,'--output-last-message')+1
$answer|ConvertTo-Json|Set-Content -LiteralPath $args[$answerIndex]
'{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":80,"output_tokens":20}}'
'@)
        $batchOutput=Join-Path ([IO.Path]::GetTempPath()) ('usc-benchmark-report-'+[guid]::NewGuid().ToString('N'))
        try {
            & $shell -NoProfile -File (Join-Path $helpers 'invoke-unity-context-benchmark.ps1') -UnityProjectRoot $fixture -CodexPath $fakeFull -OutputDirectory $batchOutput -Repeats 1 -TimeoutSeconds 10
            Check ($LASTEXITCODE -eq 0) 'Complete fixture batch succeeds'
            $batch=Get-Content -LiteralPath (Join-Path $batchOutput 'report.json') -Raw | ConvertFrom-Json
            Check ($batch.runs.Count -eq 6 -and $batch.pairs.Count -eq 3) 'Three pairs completed and graded'
            Check ($batch.runs[0].condition -eq 'baseline' -and $batch.runs[2].condition -eq 'skill') 'Pair order alternates'
            Check ($batch.runs[0].workspace -ne $batch.runs[1].workspace) 'Workers use separate workspaces'
            $env:USC_BENCHMARK_TEST_MODE='incorrect'
            & $shell -NoProfile -File (Join-Path $helpers 'invoke-unity-context-benchmark.ps1') -UnityProjectRoot $fixture -CodexPath $fakeFull -OutputDirectory "$batchOutput-incorrect" -Repeats 1 -TimeoutSeconds 10
            Check ($LASTEXITCODE -eq 1) 'Incorrect answers produce unsuccessful batch exit'
            $incorrect=Get-Content -LiteralPath "$batchOutput-incorrect/report.json" -Raw | ConvertFrom-Json
            Check ($incorrect.runs.Count -eq 6 -and $incorrect.pairs.Count -eq 2) 'Incorrect pair retained and excluded from savings'
            $env:USC_BENCHMARK_TEST_MODE='mutation'
            & $shell -NoProfile -File (Join-Path $helpers 'invoke-unity-context-benchmark.ps1') -UnityProjectRoot $fixture -CodexPath $fakeFull -OutputDirectory "$batchOutput-mutation" -Repeats 1 -TimeoutSeconds 10
            Check ($LASTEXITCODE -eq 1) 'Input mutation stops batch with unsuccessful exit'
            $mutation=Get-Content -LiteralPath "$batchOutput-mutation/report.json" -Raw | ConvertFrom-Json
            Check ($mutation.runs.Count -eq 2 -and @($mutation.runs | Where-Object status -eq 'invalid').Count -eq 2 -and $mutation.pairs.Count -eq 0) 'Changed pair invalidated without further runs'
            [IO.File]::WriteAllText($asset,$yaml)
        } finally {
            Remove-Item Env:USC_BENCHMARK_TEST_MODE -ErrorAction SilentlyContinue
            Stop-Job $bridge;Remove-Job $bridge -Force
            foreach ($directory in @($batchOutput,"$batchOutput-incorrect","$batchOutput-mutation")) {
                if (-not (Test-Path -LiteralPath $directory)) { continue }
                $batchPath=[IO.Path]::GetFullPath($directory)
                if (-not $batchPath.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)) { throw 'Report fixture escaped temp root' }
                Remove-Item -LiteralPath $batchPath -Recurse -Force
            }
        }
    }
    Write-Host "Benchmark checks passed ($assertions assertions)."
} finally {
    $resolved=[IO.Path]::GetFullPath($fixture)
    if (-not $resolved.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture escaped temp root' }
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
}
