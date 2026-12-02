#requires -Version 7.6
#requires -PSEdition Core
<#
.SYNOPSIS
Runs reviewed, three-turn Unity workflows with and without Unity Scene Context.
.DESCRIPTION
Windows only. Requires Git, a dedicated authenticated Codex home, and the reviewed Unity CLI and Pipeline versions. Use -LiveEditor for a reviewed live scenario pack. Explicitly billable unless -PreflightOnly is supplied.
Exit codes: 0 all conversations correct and valid; 1 unsuccessful batch; 2 preparation failure.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UnityProjectRoot,
    [Parameter(Mandatory)][string]$ScenarioPath,
    [Parameter(Mandatory)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ReviewedScenarioSha256,
    [Parameter(Mandatory)][string]$BenchmarkCodexHome,
    [Parameter(Mandatory)][string]$UnityCliPath,
    [switch]$PreflightOnly,
    [switch]$LiveEditor,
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
    if (-not $PreflightOnly -and [bool]$LiveEditor -ne ($pack.evidenceMode -ceq 'liveEditor')) {
        throw 'Use -LiveEditor with a reviewed liveEditor pack and omit it for saved workflow packs.'
    }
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
    $report=@{benchmarkReportVersion=7;workflowProtocolVersion=3;workflowAnswerContractVersion=2;status='preparing';repositoryRoot=$pack.repositoryRoot;gitProbes=@();smokes=@();scenarioSha256=$ReviewedScenarioSha256.ToUpperInvariant();instructionPrecedencePolicy=(Get-BenchmarkInstructionPrecedence);projectPath=$root;model=$Model;reasoningEffort=$ReasoningEffort;repeats=$Repeats;timeoutSeconds=$TimeoutSeconds;conversationTimeoutSeconds=$ConversationTimeoutSeconds;scheduledConversations=$pack.scenarios.Count*$Repeats*2;conversations=@();pairs=@();preparationMs=0;gradingMs=0;error=$null;startedAtUtc=[DateTime]::UtcNow.ToString('o');isolation='dedicated-home-with-verified-tool-inventories';score='verified factual/checklist accuracy; prose unscored'}
    $report.evidenceMode=if ($LiveEditor) { 'liveEditor' } else { 'saved' }
    Write-BenchmarkJson (Join-Path $directory 'private-scenarios.json') $pack
    if (-not $CodexPath) { $CodexPath=(Get-Command codex -ErrorAction Stop).Source }
    $CodexPath=(Resolve-Path -LiteralPath $CodexPath).Path
    if ([IO.Path]::GetExtension($CodexPath) -in @('.bat','.cmd')) { throw 'Use codex.exe or codex.ps1, not a batch wrapper.' }
    $homePath=(Resolve-Path -LiteralPath $BenchmarkCodexHome).Path
    $defaultHome=Join-Path ([Environment]::GetFolderPath('UserProfile')) '.codex'
    $homeItem=Get-Item -LiteralPath $homePath
    if ($homePath -eq $defaultHome -or -not $homeItem.PSIsContainer -or ($homeItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Use a dedicated, non-linked Codex home for the benchmark.' }
    $homeConfig=Join-Path $homePath 'config.toml'
    if (Test-Path -LiteralPath $homeConfig) {
        $configItem=Get-Item -LiteralPath $homeConfig
        if ($configItem.PSIsContainer -or ($configItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            [IO.File]::ReadAllText($homeConfig) -cnotmatch '\A[ \t\r\n]*\[windows\][ \t]*\r?\n[ \t]*sandbox[ \t]*=[ \t]*"elevated"[ \t\r\n]*\z') {
            throw 'Benchmark Codex home config may contain only the elevated Windows sandbox setting saved by provisioning.'
        }
    }
    foreach ($entry in @('rules','plugins','AGENTS.md','AGENTS.override.md')) {
        if (Test-Path -LiteralPath (Join-Path $homePath $entry)) { throw "Benchmark Codex home contains $entry. Use a dedicated authentication-only home." }
    }
    $codexEnvironment=New-WorkflowBenchmarkCodexEnvironment $homePath
    $isolationOverrides=@('-c','features.plugins=false','-c','features.remote_plugin=false','-c','features.skill_mcp_dependency_install=false',
        '-c','features.skill_search=false','-c','shell_environment_policy.exclude=["CODEX_HOME","OPENAI_API_KEY","CODEX_API_KEY"]')
    $dependency=Get-WorkflowBenchmarkDependencies $root $UnityCliPath
    $report.unityDependencies=$dependency
    if ($LiveEditor) {
        foreach ($relativePath in @('Library','Library/AgentContext','Library/AgentContext/Requests','Library/AgentContext/Responses','Library/AgentContext/Results')) {
            $item=Get-Item -LiteralPath (Join-Path $root $relativePath) -Force -ErrorAction SilentlyContinue
            if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Live benchmark bridge must use project-local directories. Found a linked path at $relativePath."
            }
        }
        $report.editorSessionId=Get-WorkflowBenchmarkEditorSession $root
        $bridgePath=(Join-Path $root 'Library/AgentContext').Replace('\','/')
        $bridgeOverride='sandbox_workspace_write.writable_roots=['+($bridgePath | ConvertTo-Json -Compress)+']'
    }
    $version=& $CodexPath --version
    if ($LASTEXITCODE -ne 0) { throw 'Codex version probe failed.' }
    $report.codexVersion=($version -join '').Trim()
    if (-not $PreflightOnly) {
        $state=Get-BenchmarkCodexState $CodexPath $directory $isolationOverrides -Models -Environment $codexEnvironment -DiagnosticPath (Join-Path $directory 'preflight.stderr.txt')
        if (-not $state.authenticated) { throw "Authenticate Codex with CODEX_HOME set to '$homePath', then retry." }
        $models=@($state.models | Where-Object model -eq $Model)
        if ($models.Count -ne 1) { throw "Requested model not available: $Model" }
    }
    $instructions=Get-WorkflowBenchmarkInstructions $root $pack
    $report.instructionHashes=$instructions.hashes
    $skillRoot=Split-Path $PSScriptRoot
    $expectedPayload=Get-WorkflowBenchmarkPayload $skillRoot
    $pluginManifest=Join-Path (Split-Path (Split-Path $skillRoot)) '.codex-plugin/plugin.json'
    $report.pluginVersion=if (Test-Path -LiteralPath $pluginManifest) { (Get-Content -LiteralPath $pluginManifest -Raw | ConvertFrom-Json).version } else { 'portable; see payload hashes' }
    $workRoot=Join-Path ([IO.Path]::GetTempPath()) ('usc-workflow-workers-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($workRoot)
    $report.workerRoot=$workRoot
    $conditions=@{}
    foreach ($condition in @('baseline','skill')) {
        $workspace=Join-Path $workRoot $condition
        foreach ($scenario in $pack.scenarios) {
            for ($repetition=1;$repetition -le $Repeats;$repetition++) {
                $id="$($scenario.id)-$repetition-$condition"
                $workerWorkspace=Join-Path $workspace $id
                [void][IO.Directory]::CreateDirectory($workerWorkspace)
                $workerSkill=Join-Path $workerWorkspace '.agents/skills/unity-scene-context'
                if ($condition -eq 'skill') {
                    [void][IO.Directory]::CreateDirectory((Split-Path $workerSkill))
                    Copy-Item -LiteralPath $skillRoot -Destination $workerSkill -Recurse -Force
                    if (-not (Test-WorkflowBenchmarkEqual (Get-WorkflowBenchmarkPayload $workerSkill) $expectedPayload)) { throw "Copied skill payload differs in $id." }
                }
                $local=Get-BenchmarkCodexState $CodexPath $workerWorkspace $isolationOverrides -Environment $codexEnvironment -DiagnosticPath (Join-Path $directory "$id-discovery.stderr.txt")
                $overrides=New-BenchmarkOverrides $local $workerSkill ($condition -eq 'skill') $Model $ReasoningEffort
                $overrides+=$isolationOverrides
                $toolEnvironment=New-WorkflowBenchmarkGitEnvironment $pack.repositoryRoot $local.config
                $conditionDependency=if ($condition -eq 'skill') { $dependency }
                $toolEnvironment.PATH=Get-WorkflowBenchmarkToolPath $conditionDependency
                $toolEnvironment.UNITY_NO_UPDATE_CHECK='1'
                $toolEnvironment.UNITY_NO_CLI_INVOKED_TELEMETRY='1'
                $overrides+=Get-WorkflowBenchmarkShellOverrides $toolEnvironment
                $expectedEditorSession=if ($LiveEditor -and $condition -eq 'skill') { $report.editorSessionId }
                if ($expectedEditorSession) { $overrides+=@('-c',$bridgeOverride) }
                $processEnvironment=$codexEnvironment+$toolEnvironment
                $checked=Get-BenchmarkCodexState $CodexPath $workerWorkspace $overrides -Environment $processEnvironment -DiagnosticPath (Join-Path $directory "$id-validation.stderr.txt")
                Assert-WorkflowBenchmarkToolInventory $checked $condition @((Join-Path $workerSkill 'SKILL.md'))
                $conditions[$id]=@{workspace=$workerWorkspace;skillPath=$workerSkill;overrides=$overrides;processEnvironment=$processEnvironment;dependency=$conditionDependency}
                $skillHash=if ($condition -eq 'skill') { $expectedPayload['SKILL.md'] }
                $probe=Test-WorkflowBenchmarkGitAccess $CodexPath $workerWorkspace $root $pack.repositoryRoot $pack.revisions $overrides $processEnvironment (Join-Path $directory "$id.git-probe.json") $conditionDependency $workerSkill $skillHash -ExpectedEditorSession $expectedEditorSession
                $report.gitProbes+=@{condition=$condition;workspace=$workerWorkspace;enabledSkills=@($checked.skills | Where-Object enabled | ForEach-Object name);result=$probe}
            }
        }
    }
    if ($LiveEditor -and (Get-WorkflowBenchmarkEditorSession $root) -cne $report.editorSessionId) {
        throw 'The Unity Editor session changed during sandbox preflight.'
    }
    if ($PreflightOnly) {
        $report.preparationMs=$watch.ElapsedMilliseconds
        $report.status='preflightPassed'
        exit 0
    }
    $snapshot=Get-WorkflowBenchmarkSnapshot $root $pack $ScenarioPath $skillRoot
    $fingerprint=Get-BenchmarkStateFingerprint $snapshot
    $report.initialSnapshot=$snapshot
    $smokeAsset=$pack.inputs.Keys | Where-Object { [IO.Path]::GetExtension($_) -in @('.prefab','.unity','.asset') } | Sort-Object | Select-Object -First 1
    if (-not $smokeAsset) { throw 'The reviewed pack needs a saved, serialized asset for worker smoke checks.' }
    foreach ($condition in @('baseline','skill')) {
        $expected=@{projectSha256=$pack.inputs[$smokeAsset]}
        if ($condition -eq 'skill') {
            $expected.skillSha256=$expectedPayload['SKILL.md']
            if ($LiveEditor) {
                $expected.editorSessionId=$report.editorSessionId
                $expected.helperOperation='assetDetails'
            } else {
                $expected.helperSha256=$pack.inputs[$smokeAsset]
                $expected.helperOperation='inspect'
            }
        }
        Write-Host "Running $condition model smoke check"
        $smoke=Invoke-WorkflowBenchmarkSmoke $CodexPath $conditions["$($pack.scenarios[0].id)-1-$condition"] $root $smokeAsset $directory $condition $expected
        $report.smokes+=$smoke
        if (-not $smoke.passed) { throw "Model smoke failed for $condition. See $($smoke.transcript) and its stderr log." }
    }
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
                if ((Get-BenchmarkHash $dependency.path) -cne $dependency.sha256) { throw 'Benchmark Unity CLI binary changed.' }
                $id="$($scenario.id)-$repetition-$condition"
                $environment=$conditions[$id]
                $workspace=$environment.workspace
                if ($condition -eq 'skill' -and -not (Test-WorkflowBenchmarkEqual (Get-WorkflowBenchmarkPayload $environment.skillPath) $expectedPayload)) {
                    throw "Copied skill payload changed before $id."
                }
                $conversation=@{scenarioId=$scenario.id;repetition=$repetition;condition=$condition;status='running';pairValidated=$false;sessionId=$null;turns=@();workspace=$workspace}
                $report.conversations+=$conversation;$pair+=$conversation
                if ($LiveEditor) {
                    if ((Get-WorkflowBenchmarkEditorSession $root) -cne $report.editorSessionId) { throw 'Editor session changed before a conversation.' }
                    $bridgeResponses=Join-Path $root 'Library/AgentContext/Responses'
                    $seenResponses=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                    foreach ($file in Get-ChildItem -LiteralPath $bridgeResponses -Filter '*.response.json' -File) { $null=$seenResponses.Add($file.Name) }
                }
                $conversationWatch=[Diagnostics.Stopwatch]::StartNew()
                for ($i=0;$i -lt 3;$i++) {
                    $turn=$scenario.turns[$i];$number=$i+1;$prefix="$id-turn-$number"
                    $remaining=$ConversationTimeoutSeconds-$conversationWatch.Elapsed.TotalSeconds
                    if ($remaining -le 0) { $conversation.status='timeout';$conversation.error='Conversation deadline exceeded.';break }
                    $schemaPath=Join-Path $workspace "turn-$number.schema.json"
                    Write-BenchmarkJson $schemaPath $turn.responseSchema
                    $prompt=New-WorkflowBenchmarkPrompt $root $scenario $turn $instructions.text $condition $environment.skillPath $number $environment.dependency -LiveEditor:$LiveEditor
                    [IO.File]::WriteAllText((Join-Path $directory "$prefix.prompt.txt"),$prompt)
                    $arguments=Get-WorkflowBenchmarkExecArguments $environment
                    if ($conversation.sessionId) { $arguments+=@('resume',$conversation.sessionId) }
                    $arguments+=@('--json','--skip-git-repo-check','--output-schema',$schemaPath,'--output-last-message',(Join-Path $directory "$prefix.answer.json"),'-')
                    Write-Host "[$prefix] Starting $Model ($ReasoningEffort)"
                    $budget=[int][Math]::Ceiling([Math]::Min($TimeoutSeconds,$remaining))
                    $run=Invoke-BenchmarkWorker $CodexPath $arguments $workspace $prompt (Join-Path $directory "$prefix.jsonl") (Join-Path $directory "$prefix.stderr.txt") $budget $environment.processEnvironment
                    $run.number=$number;$run.answerPath="$prefix.answer.json";$run.promptPath="$prefix.prompt.txt";$run.transcript="$prefix.jsonl";$run.answerDiagnostics=@();$run.checks=@()
                    $conversation.turns+=$run
                    $forbidden=@($directory,$homePath,(Split-Path $ScenarioPath),'private-scenarios.json','report.json','report.md')
                    $forbidden+=@($report.conversations | Where-Object workspace -ne $workspace | ForEach-Object workspace)
                    $forbidden+=@($conditions.Values.workspace | Where-Object { $_ -ne $environment.workspace })
                    if ($condition -eq 'baseline') { $forbidden+=@($skillRoot,$dependency.path,'unity.exe','SKILL.md','AgentContext','unity-scene-context','invoke-unity-asset-context','invoke-unity-vcs-diff','invoke-unity-change-summary','unity-serialized-context','invoke-unity-live-evidence','invoke-agent-context') }
                    $run.auditPaths=$forbidden
                    $previous=if ($i -gt 0) { $conversation.turns[$i-1].telemetry } else { $null }
                    $run.telemetry=Get-WorkflowBenchmarkTelemetry (Join-Path $directory $run.transcript) $forbidden $workspace $previous -ForbidUnityCli:($condition -eq 'baseline')
                    if ($LiveEditor) {
                        $run.editorResponses=@(Get-WorkflowBenchmarkEditorResponses $bridgeResponses $seenResponses $root $report.editorSessionId $scenario.assetPaths)
                        if ($condition -eq 'baseline' -and $run.editorResponses.Count) {
                            $run.telemetry.violations+='Control turn generated an Editor response.'
                        } elseif ($condition -eq 'skill') {
                            if (@($run.editorResponses | Where-Object dirty).Count) { $run.telemetry.violations+='Editor evidence included unsaved content.' }
                            if ($run.telemetry.helperResponses.complete -or $run.telemetry.helperResponses.partial -or $run.telemetry.helperResponses.failedIncomplete) {
                                $run.telemetry.violations+='Treatment used saved inspection in a measured live turn.'
                            }
                            if ($i -eq 0 -and -not @($run.editorResponses | Where-Object eligible).Count) {
                                $run.telemetry.violations+='Treatment did not obtain a successful Editor query for a reviewed asset on the first turn.'
                            }
                        }
                    }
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
                    Set-WorkflowBenchmarkTurnGrade $run $turn (Join-Path $directory $run.answerPath)
                    $report.gradingMs+=$gradingWatch.ElapsedMilliseconds
                    Write-Host "[$prefix] $($run.status), $($run.elapsedMs) ms"
                    Write-WorkflowBenchmarkReport $directory $report
                    if ($run.status -in @('timeout','executionFailure','invalid')) { $conversation.status=$run.status;break }
                }
                if ($conversation.status -eq 'running') {
                    $conversation.status=Get-WorkflowBenchmarkConversationStatus $conversation.turns
                }
                $copyChanged=$false
                if ($condition -eq 'skill') {
                    try { $copyChanged=-not (Test-WorkflowBenchmarkEqual (Get-WorkflowBenchmarkPayload $environment.skillPath) $expectedPayload) }
                    catch { $copyChanged=$true }
                }
                if ($LiveEditor -and (Get-WorkflowBenchmarkEditorSession $root) -cne $report.editorSessionId) { throw 'Editor session changed during a conversation.' }
                if ($copyChanged -or (Get-BenchmarkStateFingerprint (Get-WorkflowBenchmarkSnapshot $root $pack $ScenarioPath $skillRoot)) -cne $fingerprint -or (Get-BenchmarkHash $dependency.path) -cne $dependency.sha256) {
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
