#requires -Version 7.6
#requires -PSEdition Core
<#
.SYNOPSIS
Runs reviewed, three-turn saved-state workflows with and without Unity Scene Context.
.DESCRIPTION
Windows only. Requires Git and authenticated Codex, but no Editor. Explicitly billable.
Exit codes: 0 all conversations correct and valid; 1 unsuccessful batch; 2 preparation failure.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UnityProjectRoot,
    [Parameter(Mandatory)][string]$ScenarioPath,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ReviewedScenarioSha256,
    [string]$CodexPath,
    [string]$OutputDirectory,
    [ValidateRange(1,100)][int]$Repeats=2,
    [ValidateRange(1,3600)][int]$TimeoutSeconds=300,
    [ValidateRange(1,10800)][int]$ConversationTimeoutSeconds=600,
    [string]$Model='gpt-6-luna',
    [ValidateSet('minimal','low','medium','high','xhigh','max','ultra')][string]$ReasoningEffort='high'
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-context-benchmark.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-workflow-benchmark.psm1') -DisableNameChecking
$lock=$null;$report=$null;$directory=$null;$exitCode=2
$watch=[Diagnostics.Stopwatch]::StartNew()
try {
    if (-not $IsWindows) { throw 'The workflow launcher currently supports Windows only.' }
    $root=ConvertTo-AgentFullPath (Resolve-Path -LiteralPath $UnityProjectRoot).Path
    $ScenarioPath=ConvertTo-AgentFullPath (Resolve-Path -LiteralPath $ScenarioPath).Path
    foreach ($name in @('Assets','Packages','ProjectSettings')) {
        if (-not (Test-Path -LiteralPath (Join-Path $root $name) -PathType Container)) { throw "Missing Unity project directory: $name" }
    }
    if ((Get-BenchmarkHash $ScenarioPath) -ine $ReviewedScenarioSha256) { throw 'Scenario pack differs from the reviewed SHA256. Review the changed pack before running.' }
    $pack=Get-Content -LiteralPath $ScenarioPath -Raw | ConvertFrom-Json -AsHashtable
    Assert-WorkflowBenchmarkPack $pack $root
    $lockKey=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant())))
    $lockDirectory=Join-Path ([IO.Path]::GetTempPath()) 'usc-benchmark-locks'
    [void][IO.Directory]::CreateDirectory($lockDirectory)
    try { $lock=[IO.File]::Open((Join-Path $lockDirectory "$lockKey.lock"),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
    catch { throw 'Another benchmark holds this project lock.' }
    if (-not $OutputDirectory) { $OutputDirectory=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) ('UnitySceneContext/benchmarks/workflow-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)) }
    $directory=ConvertTo-AgentFullPath $OutputDirectory
    foreach ($privatePath in @($directory,$ScenarioPath)) {
        if ($privatePath.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $privatePath.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Reports and private packs must be outside the project.' }
    }
    if (Test-Path -LiteralPath $directory) { throw 'OutputDirectory already exists; earlier reports are never overwritten.' }
    [void][IO.Directory]::CreateDirectory($directory)
    $report=@{benchmarkReportVersion=5;workflowProtocolVersion=3;workflowAnswerContractVersion=2;status='preparing';repositoryRoot=$pack.repositoryRoot;gitProbes=@();scenarioSha256=$ReviewedScenarioSha256.ToUpperInvariant();instructionPrecedencePolicy=(Get-BenchmarkInstructionPrecedence);projectPath=$root;model=$Model;reasoningEffort=$ReasoningEffort;repeats=$Repeats;timeoutSeconds=$TimeoutSeconds;conversationTimeoutSeconds=$ConversationTimeoutSeconds;scheduledConversations=$pack.scenarios.Count*$Repeats*2;conversations=@();pairs=@();preparationMs=0;gradingMs=0;error=$null;startedAtUtc=[DateTime]::UtcNow.ToString('o');isolation='controlled-and-audited';score='verified factual/checklist accuracy; prose unscored'}
    Write-BenchmarkJson (Join-Path $directory 'private-scenarios.json') $pack
    if (-not $CodexPath) { $CodexPath=(Get-Command codex -ErrorAction Stop).Source }
    $CodexPath=(Resolve-Path -LiteralPath $CodexPath).Path
    if ([IO.Path]::GetExtension($CodexPath) -in @('.bat','.cmd')) { throw 'Use codex.exe or codex.ps1, not a batch wrapper.' }
    $version=& $CodexPath --version
    if ($LASTEXITCODE -ne 0) { throw 'Codex version probe failed.' }
    $report.codexVersion=($version -join '').Trim()
    $state=Get-BenchmarkCodexState $CodexPath $root -Models -DiagnosticPath (Join-Path $directory 'preflight.stderr.txt')
    if (-not $state.authenticated) { throw 'Codex is not authenticated. Run codex login and retry.' }
    $models=@($state.models | Where-Object model -eq $Model)
    if ($models.Count -ne 1) { throw "Requested model not available: $Model" }
    $instructions=Get-WorkflowBenchmarkInstructions $root $pack
    $report.instructionHashes=$instructions.hashes
    $skillRoot=Split-Path $PSScriptRoot
    $pluginManifest=Join-Path (Split-Path (Split-Path $skillRoot)) '.codex-plugin/plugin.json'
    $report.pluginVersion=if (Test-Path -LiteralPath $pluginManifest) { (Get-Content -LiteralPath $pluginManifest -Raw | ConvertFrom-Json).version } else { 'portable; see payload hashes' }
    $workRoot=Join-Path ([IO.Path]::GetTempPath()) ('usc-workflow-workers-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($workRoot)
    $report.workerRoot=$workRoot
    $conditions=@{}
    foreach ($condition in @('baseline','skill')) {
        $workspace=Join-Path $workRoot $condition
        $linkedSkill=Join-Path $workspace '.agents/skills/unity-scene-context'
        [void][IO.Directory]::CreateDirectory((Split-Path $linkedSkill))
        if ($condition -eq 'skill') { $null=New-Item -ItemType Junction -Path $linkedSkill -Target $skillRoot }
        $local=Get-BenchmarkCodexState $CodexPath $workspace -DiagnosticPath (Join-Path $directory "$condition-discovery.stderr.txt")
        $local.skills=@($state.skills)+@($local.skills)
        $overrides=New-BenchmarkOverrides $local $linkedSkill ($condition -eq 'skill') $Model $ReasoningEffort
        $gitEnvironment=New-WorkflowBenchmarkGitEnvironment $pack.repositoryRoot $local.config
        if ($condition -eq 'skill' -and -not (Test-WorkflowBenchmarkEqual $gitEnvironment $conditions.baseline.gitEnvironment)) { throw 'Conditions resolve different Git environment settings.' }
        $overrides+=Get-WorkflowBenchmarkGitOverrides $gitEnvironment
        $checked=Get-BenchmarkCodexState $CodexPath $workspace $overrides -DiagnosticPath (Join-Path $directory "$condition-validation.stderr.txt")
        $enabled=@($checked.skills | Where-Object enabled)
        if (@($enabled | Where-Object { $_.name -notmatch '(^|:)unity-scene-context$' -or $condition -eq 'baseline' }).Count -or ($condition -eq 'skill' -and $enabled.Count -ne 1)) { throw "Skill isolation failed for $condition" }
        $conditions[$condition]=@{workspace=$workspace;skillPath=$linkedSkill;overrides=$overrides;gitEnvironment=$gitEnvironment}
        foreach ($scenario in $pack.scenarios) {
            for ($repetition=1;$repetition -le $Repeats;$repetition++) {
                $id="$($scenario.id)-$repetition-$condition"
                $workerWorkspace=Join-Path $workspace $id
                [void][IO.Directory]::CreateDirectory($workerWorkspace)
                $probe=Test-WorkflowBenchmarkGitAccess $CodexPath $workerWorkspace $root $pack.repositoryRoot $pack.revisions $overrides $gitEnvironment (Join-Path $directory "$id.git-probe.json")
                $report.gitProbes+=@{condition=$condition;workspace=$workerWorkspace;result=$probe}
            }
        }
    }
    $snapshot=Get-WorkflowBenchmarkSnapshot $root $pack $ScenarioPath $skillRoot
    $fingerprint=Get-BenchmarkStateFingerprint $snapshot
    $report.initialSnapshot=$snapshot
    $report.preparationMs=$watch.ElapsedMilliseconds
    $report.status='running';$exitCode=1
    Write-WorkflowBenchmarkReport $directory $report
    $sessions=@{};$pairNumber=0
    foreach ($scenario in $pack.scenarios) {
        for ($repetition=1;$repetition -le $Repeats;$repetition++) {
            $pair=@()
            $order=if ($pairNumber++ % 2) { @('skill','baseline') } else { @('baseline','skill') }
            foreach ($condition in $order) {
                if ((Get-BenchmarkStateFingerprint (Get-WorkflowBenchmarkSnapshot $root $pack $ScenarioPath $skillRoot)) -cne $fingerprint) { throw 'Project, instructions, pack or skill changed; stopping without restoring files.' }
                $environment=$conditions[$condition]
                $id="$($scenario.id)-$repetition-$condition"
                $workspace=Join-Path $environment.workspace $id
                [void][IO.Directory]::CreateDirectory($workspace)
                $conversation=@{scenarioId=$scenario.id;repetition=$repetition;condition=$condition;status='running';pairValidated=$false;sessionId=$null;turns=@();workspace=$workspace}
                $report.conversations+=$conversation;$pair+=$conversation
                $conversationWatch=[Diagnostics.Stopwatch]::StartNew()
                for ($i=0;$i -lt 3;$i++) {
                    $turn=$scenario.turns[$i];$number=$i+1;$prefix="$id-turn-$number"
                    $remaining=$ConversationTimeoutSeconds-$conversationWatch.Elapsed.TotalSeconds
                    if ($remaining -le 0) { $conversation.status='timeout';$conversation.error='Conversation deadline exceeded.';break }
                    $schemaPath=Join-Path $workspace "turn-$number.schema.json"
                    Write-BenchmarkJson $schemaPath $turn.responseSchema
                    $prompt=New-WorkflowBenchmarkPrompt $root $scenario $turn $instructions.text $condition $environment.skillPath $number
                    [IO.File]::WriteAllText((Join-Path $directory "$prefix.prompt.txt"),$prompt)
                    $arguments=@('exec','--cd',$workspace,'--sandbox','workspace-write')+$environment.overrides
                    if ($conversation.sessionId) { $arguments+=@('resume',$conversation.sessionId) }
                    $arguments+=@('--json','--skip-git-repo-check','--output-schema',$schemaPath,'--output-last-message',(Join-Path $directory "$prefix.answer.json"),'-')
                    Write-Host "[$prefix] Starting $Model ($ReasoningEffort)"
                    $budget=[int][Math]::Ceiling([Math]::Min($TimeoutSeconds,$remaining))
                    $run=Invoke-BenchmarkWorker $CodexPath $arguments $workspace $prompt (Join-Path $directory "$prefix.jsonl") (Join-Path $directory "$prefix.stderr.txt") $budget $environment.gitEnvironment
                    $run.number=$number;$run.answerPath="$prefix.answer.json";$run.promptPath="$prefix.prompt.txt";$run.transcript="$prefix.jsonl";$run.answerDiagnostics=@();$run.checks=@()
                    $conversation.turns+=$run
                    $forbidden=@($directory,(Split-Path $ScenarioPath),'private-scenarios.json','report.json','report.md')
                    $forbidden+=@($report.conversations | Where-Object workspace -ne $workspace | ForEach-Object workspace)
                    $forbidden+=@($conditions.Values.workspace | Where-Object { $_ -ne $environment.workspace })
                    if ($condition -eq 'baseline') { $forbidden+=@($skillRoot,'SKILL.md','AgentContext','unity-scene-context','invoke-unity-asset-context','unity-serialized-context') }
                    $previous=if ($i -gt 0) { $conversation.turns[$i-1].telemetry } else { $null }
                    $run.telemetry=Get-WorkflowBenchmarkTelemetry (Join-Path $directory $run.transcript) $forbidden $workspace $previous
                    if ($run.telemetry.telemetryFailed) { $run.error=$run.telemetry.telemetryError }
                    $run.status=if ($run.executionStatus -ne 'completed') { $run.executionStatus } elseif ($run.telemetry.violations.Count) { 'invalid' } elseif ($run.telemetry.telemetryFailed) { 'executionFailure' } else { 'completed' }
                    if ($conversationWatch.Elapsed.TotalSeconds -gt $ConversationTimeoutSeconds) { $run.status='timeout';$run.error='Conversation deadline exceeded.' }
                    if ($run.status -eq 'completed') {
                        try {
                            $session=Get-WorkflowBenchmarkSession (Join-Path $directory $run.transcript) $conversation.sessionId
                            if (-not $conversation.sessionId -and $sessions.ContainsKey($session)) { throw 'Session reused by another conversation.' }
                            $conversation.sessionId=$session;$sessions[$session]=$id
                        } catch { $run.status='executionFailure';$run.error=$_.Exception.Message }
                    }
                    $gradingWatch=[Diagnostics.Stopwatch]::StartNew()
                    $answer=$null
                    try { $answer=Get-Content -LiteralPath (Join-Path $directory $run.answerPath) -Raw | ConvertFrom-Json -AsHashtable } catch { }
                    $evaluation=Get-WorkflowBenchmarkEvaluation $turn $answer
                    $run.answerGrade=$evaluation.status;$run.answerDiagnostics=$evaluation.diagnostics;$run.checks=$evaluation.checks
                    if ($run.status -eq 'completed') {
                        $run.status=$evaluation.status
                        if ($null -eq $answer -or -not (Test-Json -Json (ConvertTo-Json -InputObject $answer -Depth 90) -Schema (ConvertTo-Json -InputObject $turn.responseSchema -Depth 90) -ErrorAction SilentlyContinue)) {
                            $run.status='incomplete';$run.error='Answer does not match the public response schema.'
                            $run.answerDiagnostics+=@{checkId='responseSchema';pointer='/';reason='invalidAnswerShape';required=$true;expected=$turn.responseSchema;actual=$answer}
                            if ($evaluation.status -eq 'incorrect') { $run.status='incorrect' }
                        }
                    }
                    $report.gradingMs+=$gradingWatch.ElapsedMilliseconds
                    Write-Host "[$prefix] $($run.status), $($run.elapsedMs) ms"
                    Write-WorkflowBenchmarkReport $directory $report
                    if ($run.status -in @('timeout','executionFailure','invalid')) { $conversation.status=$run.status;break }
                }
                if ($conversation.status -eq 'running') {
                    $statuses=@($conversation.turns | ForEach-Object status)
                    $conversation.status=if ($statuses -contains 'incorrect') { 'incorrect' } elseif ($statuses -contains 'incomplete') { 'incomplete' } elseif ($statuses -contains 'needsReview') { 'needsReview' } else { 'correct' }
                }
                if ((Get-BenchmarkStateFingerprint (Get-WorkflowBenchmarkSnapshot $root $pack $ScenarioPath $skillRoot)) -cne $fingerprint) {
                    foreach ($affected in $pair) { $affected.status='invalid';$affected.error='Inputs changed during the pair.' }
                    throw 'Inputs changed; affected pair invalidated and batch stopped without restoring files.'
                }
                Write-WorkflowBenchmarkReport $directory $report
            }
            foreach ($conversation in $pair) { $conversation.pairValidated=$true }
            Write-WorkflowBenchmarkReport $directory $report
        }
    }
    $report.status='completed'
    $exitCode=if (@($report.conversations | Where-Object status -ne 'correct').Count) { 1 } else { 0 }
} catch {
    if ($report) { $report.error=$_.Exception.Message;$report.status=if ($report.conversations.Count) { 'incomplete' } else { 'preparationFailed' } }
    Write-Warning $_.Exception.Message
} finally {
    try {
        if ($report) {
            foreach ($conversation in $report.conversations | Where-Object { -not $_.pairValidated -and $_.status -in @('running','correct','incorrect','incomplete','needsReview') }) { $conversation.status='invalid';$conversation.error='Pair verification did not complete.' }
            if ($report.status -eq 'running') { $report.status='interrupted' }
            $report.totalElapsedMs=$watch.ElapsedMilliseconds
            Write-WorkflowBenchmarkReport $directory $report
            Write-Host "Report: $(Join-Path $directory 'report.md')"
        }
    } finally { if ($lock) { $lock.Dispose() } }
}
exit $exitCode
