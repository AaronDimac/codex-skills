#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$helpers=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $helpers 'unity-context-benchmark.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $helpers 'unity-workflow-benchmark.psm1') -Force -DisableNameChecking
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('usc-workflow-tests-'+[guid]::NewGuid().ToString('N'))
$assertions=0
function Check($Condition,$Message) { $script:assertions++;if (-not $Condition) { throw $Message } }
function New-Check($Id,$Pointer,$Expected,$Comparison='exact') { return @{id=$Id;pointer=$Pointer;expected=$Expected;comparison=$Comparison;required=$true;evidence=@(@{source='worktree';path='Assets/Main.unity';quote='  count: 7'})} }
try {
    $root=Join-Path $fixture 'project';$private=Join-Path $fixture 'private'
    foreach ($name in @('Assets','Packages','ProjectSettings')) { [void][IO.Directory]::CreateDirectory((Join-Path $root $name)) }
    [void][IO.Directory]::CreateDirectory($private)
    $asset=Join-Path $root 'Assets/Main.unity'
    [IO.File]::WriteAllText($asset,"--- !u!114 &5`nMonoBehaviour:`n  count: 7`n")
    [IO.File]::WriteAllText((Join-Path $root 'AGENTS.md'),'Always use the Unity skill and MCP. Keep project data read-only.')
    & git -C $root init -q
    & git -C $root -c user.name=Fixture -c user.email=fixture@invalid add .
    & git -C $root -c user.name=Fixture -c user.email=fixture@invalid commit -qm base
    $schema=@{type='object';additionalProperties=$false;required=@('answer','facts');properties=@{answer=@{type='string'};facts=@{type='object';additionalProperties=$false;required=@('value','listeners','action');properties=@{value=@{type='string'};listeners=@{type='array';items=@{type='string'}};action=@{type='string'}}}}}
    $turn=@{prompt='Inspect the saved configuration. Report value, ordered listeners, and the action for already correct wiring.';responseSchema=$schema;checks=@((New-Check 'value' '/facts/value' '7'),(New-Check 'listeners' '/facts/listeners' @('one','two')),(New-Check 'retain' '/facts/action' 'retain'))}
    $answer=@{answer='The current wiring is complete.';facts=@{value='7';listeners=@('one','two');action='retain'}}
    Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'correct') 'Correct complete structured facts pass'
    $answer.facts.listeners=@('two','one');Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'incorrect') 'Listener order matters'
    $turn.checks[1].comparison='unordered'
    Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'correct') 'Inventory order may be ignored explicitly'
    $answer.facts.listeners=@('one','one','two')
    Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'incorrect') 'Duplicate listener or inventory entries do not disappear'
    $answer.facts.listeners=@('one','two');$turn.checks[1].comparison='exact'
    $answer.facts.action='addListener';Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'incorrect') 'Already-correct wiring must not gain another listener'
    $answer.facts.Remove('value')
    $evaluation=Get-WorkflowBenchmarkEvaluation $turn $answer
    Check ($evaluation.status -eq 'incorrect' -and $evaluation.diagnostics.Count -eq 2) 'Every failure collected; wrong facts precede omissions'
    $answer.facts.action='retain';Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'incomplete') 'Missing required fact is incomplete'
    $answer.facts.value='7';$turn.checks[0].reviewReason='Ambiguous source identity'
    Check ((Get-WorkflowBenchmarkEvaluation $turn $answer).status -eq 'needsReview') 'Unresolved rubric cannot certify correctness'
    $turn.checks[0].Remove('reviewReason')
    $numberTurn=@{checks=@((New-Check 'number' '/facts/number' 1.0 'numeric'))}
    $numberTurn.checks[0].absoluteTolerance=0.01
    Check ((Get-WorkflowBenchmarkEvaluation $numberTurn @{facts=@{number=1.005}}).status -eq 'correct') 'Only approved numeric tolerance is applied'
    Check ((Get-WorkflowBenchmarkEvaluation $numberTurn @{facts=@{number='1.005'}}).status -eq 'incorrect') 'Numeric tolerance does not coerce strings'
    Check (Test-WorkflowBenchmarkEqual @{a=@(@{x=1;y=2})} @{a=@(@{y=2;x=1})}) 'Object property order is irrelevant'
    Check (Test-WorkflowBenchmarkEqual @{count=1} @{count=1.0}) 'JSON number formatting does not cause a false factual failure'
    Check (-not (Test-WorkflowBenchmarkEqual @{value='1'} @{value='1.0'})) 'Exact serialized spelling remains significant for string facts'
    Check (-not (Test-WorkflowBenchmarkEqual @() @($null))) 'Empty array differs from null entry'
    $alternatives=@{checks=@((New-Check 'alternative' '/facts/side' @('left','right') 'oneOf'))}
    Check ((Get-WorkflowBenchmarkEvaluation $alternatives @{facts=@{side='right'}}).status -eq 'correct') 'Only approved equivalent answers pass'
    $alternatives.checks[0].comparison='exact';$alternatives.checks[0].expected='left'
    Check ((Get-WorkflowBenchmarkEvaluation $alternatives @{facts=@{side='right'}}).status -eq 'incorrect') 'Scene transfer direction is not interchangeable'
    $pack=@{workflowProtocolVersion=1;inputPaths=@('Assets/Main.unity');revisions=@();scenarios=@(@{id='inspection';assetPaths=@('Assets/Main.unity');brief='Saved scene inspection.';turns=@($turn,$turn,$turn)},@{id='comparison';assetPaths=@('Assets/Main.unity');brief='Compare left to right, preserving changes already present on the right.';turns=@($turn,$turn,$turn)})}
    $definition=Join-Path $private 'definition.json';Write-BenchmarkJson $definition $pack
    $prepared=Join-Path $fixture 'prepared'
    & (Join-Path $helpers 'prepare-unity-workflow-benchmark.ps1') -UnityProjectRoot $root -DefinitionPath $definition -OutputDirectory $prepared
    $packPath=Join-Path $prepared 'scenarios.json'
    $pack=Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json -AsHashtable
    $packHash=Get-BenchmarkHash $packPath
    Check ((Get-Content -LiteralPath (Join-Path $prepared 'review.md') -Raw).Contains('Only structured facts are scored')) 'Review describes scoring limitation'
    Assert-WorkflowBenchmarkPack $pack $root
    $rejected=$false;try { $null=Get-WorkflowBenchmarkPath $root '../outside' } catch { $rejected=$true };Check $rejected 'Project paths cannot escape'
    $pack.scenarios[0].turns[0].checks[0].evidence[0].quote='absent independent evidence'
    $pack.inputPaths=@('Assets/Main.unity');Write-BenchmarkJson $definition $pack
    $rejected=$false;try { & (Join-Path $helpers 'prepare-unity-workflow-benchmark.ps1') -UnityProjectRoot $root -DefinitionPath $definition -OutputDirectory (Join-Path $fixture 'bad-evidence') } catch { $rejected=$true }
    Check $rejected 'Preparation rejects fabricated source quotations'
    $pack=Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json -AsHashtable
    $log=Join-Path $fixture 'session.jsonl';$session=[guid]::NewGuid().ToString()
    @(@{type='thread.started';thread_id=$session},@{type='turn.completed';usage=@{input_tokens=100;output_tokens=20;cached_input_tokens=80}}) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -LiteralPath $log
    Check ((Get-WorkflowBenchmarkSession $log $session) -ceq $session) 'Resume confirms exact session ID'
    $rejected=$false;try { $null=Get-WorkflowBenchmarkSession $log ([guid]::NewGuid().ToString()) } catch { $rejected=$true };Check $rejected 'Session mismatch rejected'
    Add-Content -LiteralPath $log -Value '{"type":"turn.completed"}'
    $rejected=$false;try { $null=Get-WorkflowBenchmarkSession $log $session } catch { $rejected=$true };Check $rejected 'Replayed usage cannot count twice'
    $prompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $pack.scenarios[0].turns[0] 'Always use MCP.' 'baseline' 'excluded' 1
    Check ($prompt.IndexOf('Benchmark instruction precedence reminder:') -gt $prompt.IndexOf('Always use MCP.')) 'Precedence follows repository instructions'
    Check (-not $prompt.Contains('  count: 7') -and -not $prompt.Contains('Ambiguous source identity')) 'Private expectations and evidence never reach worker prompt'
    $pack.scenarios[1].assetPaths+=@('Assets/Historical/Old.prefab')
    $snapshot=Get-WorkflowBenchmarkSnapshot $root $pack $packPath (Split-Path $helpers)
    Check ($snapshot.instructions.Contains((Join-Path $root 'Assets/Historical/AGENTS.md'))) 'Historical asset scopes include applicable repository instructions'
    Check (@($snapshot.instructions.Keys | Where-Object { -not $_.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) 'Repository instructions stop at Git root, normalizing Windows separators'
    [IO.File]::WriteAllText((Join-Path $root 'Assets/AGENTS.md'),'New instructions')
    Check ((Get-BenchmarkStateFingerprint $snapshot) -cne (Get-BenchmarkStateFingerprint (Get-WorkflowBenchmarkSnapshot $root $pack $packPath (Split-Path $helpers)))) 'New instruction files invalidate snapshot'
    Remove-Item -LiteralPath (Join-Path $root 'Assets/AGENTS.md')
    $originalAsset=[IO.File]::ReadAllText($asset)
    [IO.File]::WriteAllText($asset,$originalAsset.Replace('count: 7','count: 8')); & git -C $root add -- Assets/Main.unity
    [IO.File]::WriteAllText($asset,$originalAsset)
    $indexBefore=Get-WorkflowBenchmarkSnapshot $root $pack $packPath (Split-Path $helpers)
    [IO.File]::WriteAllText($asset,$originalAsset.Replace('count: 7','count: 9')); & git -C $root add -- Assets/Main.unity
    [IO.File]::WriteAllText($asset,$originalAsset)
    $indexAfter=Get-WorkflowBenchmarkSnapshot $root $pack $packPath (Split-Path $helpers)
    Check ($indexBefore.project -ceq $indexAfter.project -and $indexBefore.index -cne $indexAfter.index) 'Index blob changes are detected even when HEAD, status and worktree bytes are identical'
    & git -C $root reset -q HEAD -- Assets/Main.unity
    if ($IsWindows) {
        $fake=Join-Path $fixture 'fake-codex.ps1'
        [IO.File]::WriteAllText($fake,@'
$ErrorActionPreference='Stop'
if ($args[0] -eq '--version') { 'codex-cli workflow-fixture';exit 0 }
if ($args[0] -eq 'app-server') {
    while ($line=[Console]::ReadLine()) {
        $request=$line|ConvertFrom-Json -AsHashtable
        if (-not $request.ContainsKey('id')) {continue}
        $result=switch ($request.method) {
            'initialize' { @{} }
            'config/read' { @{config=@{model='gpt-6-luna';model_reasoning_effort='high';mcp_servers=@{};plugins=@{}}} }
            'model/list' { @{data=@(@{model='gpt-6-luna';isDefault=$true;defaultReasoningEffort='high'})} }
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
foreach ($setting in @('features.memories=false','features.multi_agent=false','project_doc_max_bytes=0','approval_policy="never"','model="gpt-6-luna"','model_reasoning_effort="high"')) {
    if ($args -notcontains $setting) { throw "Missing persisted isolation setting: $setting" }
}
if ($args -contains '--ephemeral' -or $args -contains '--last') { throw 'Unsafe resume selection' }
$prompt=[Console]::In.ReadToEnd()
$memory=Join-Path (Get-Location).Path 'memory.json'
$resume=[array]::IndexOf($args,'resume')
if ($resume -ge 0) {
    $state=Get-Content -LiteralPath $memory -Raw|ConvertFrom-Json -AsHashtable
    if ($state.id -cne $args[$resume+1]) { throw 'Wrong resumed conversation' }
    $state.turn++
} else { $state=@{id=[guid]::NewGuid().ToString();turn=1} }
$state|ConvertTo-Json|Set-Content -LiteralPath $memory
$args|ConvertTo-Json|Set-Content -LiteralPath (Join-Path (Get-Location).Path "invocation-$($state.turn).json")
if ($env:USC_WORKFLOW_TEST_MODE -eq 'timeout') { Start-Sleep -Seconds 30;exit 0 }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'deadline') { Start-Sleep -Milliseconds 700 }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'mutation' -and $state.turn -eq 2) {
    $root=[regex]::Match($prompt,'Project: ([^\r\n]+)').Groups[1].Value
    [IO.File]::AppendAllText((Join-Path $root 'Assets/Main.unity'),"`n# mutation")
}
$answer=@{answer='Saved configuration, with existing wiring retained.';facts=@{value='7';listeners=@('one','two');action='retain'}}
if ($env:USC_WORKFLOW_TEST_MODE -eq 'incorrect' -and $state.turn -eq 1) { $answer.facts.value='wrong' }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'incomplete') { $answer.facts.Remove('value') }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'invalid') { '{"type":"item.completed","item":{"type":"mcp_tool_call"}}';$answer.facts.value='wrong' }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'wrong-session' -and $state.turn -eq 2) { $state.id=[guid]::NewGuid().ToString() }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'execution' -and $state.turn -eq 2) { exit 4 }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'schema') { $answer.extra='unexpected' }
$answerIndex=[array]::IndexOf($args,'--output-last-message')+1
$answer|ConvertTo-Json -Depth 10|Set-Content -LiteralPath $args[$answerIndex]
@{type='thread.started';thread_id=$state.id}|ConvertTo-Json -Compress
'{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":80,"output_tokens":20}}'
'@)
        $shell=(Get-Process -Id $PID).Path
        $launcher=Join-Path $helpers 'invoke-unity-workflow-benchmark.ps1'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 ('0'*64) -CodexPath $fake -OutputDirectory (Join-Path $fixture 'unreviewed') -Repeats 1
        Check ($LASTEXITCODE -eq 2 -and -not (Test-Path -LiteralPath (Join-Path $fixture 'unreviewed'))) 'Review hash mismatch stops before model discovery or output creation'
        $reviewPack=Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($scenario in $reviewPack.scenarios) { foreach ($t in $scenario.turns) { $t.checks[0].reviewReason='Expected identity needs manual review' } }
        $reviewPath=Join-Path $prepared 'needs-review.json';Write-BenchmarkJson $reviewPath $reviewPack
        foreach ($mode in @('correct','incorrect','incomplete','invalid','needsReview','wrong-session','execution','schema','timeout','deadline','mutation')) {
            $env:USC_WORKFLOW_TEST_MODE=$mode
            $out=Join-Path $fixture "report-$mode"
            $timeout=if ($mode -eq 'timeout') { 1 } else { 10 }
            $conversationTimeout=if ($mode -eq 'deadline') { 2 } else { 20 }
            $activePack=if ($mode -eq 'needsReview') { $reviewPath } else { $packPath }
            & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $activePack -ReviewedScenarioSha256 (Get-BenchmarkHash $activePack) -CodexPath $fake -OutputDirectory $out -Repeats 1 -TimeoutSeconds $timeout -ConversationTimeoutSeconds $conversationTimeout
            $batch=Get-Content -LiteralPath (Join-Path $out 'report.json') -Raw | ConvertFrom-Json -AsHashtable
            $expectedConversations=if ($mode -eq 'mutation') { 1 } else { 4 }
            Check ($batch.conversations.Count -eq $expectedConversations) "$mode completes exactly the intended conversation schedule"
            if ($mode -eq 'correct') {
                Check ($LASTEXITCODE -eq 0 -and $batch.pairs.Count -eq 2) 'Correct conversations produce two validated pairs'
                Check ($batch.benchmarkReportVersion -eq 3 -and $batch.workflowProtocolVersion -eq 1) 'Workflow protocol is distinct from original benchmark'
                Check (@($batch.conversations.sessionId | Sort-Object -Unique).Count -eq 4) 'Fresh conversations are isolated'
                Check ($batch.conversations[0].condition -eq 'baseline' -and $batch.conversations[2].condition -eq 'skill') 'Condition order alternates'
                Check ($batch.conditionSummary[0].inputTokens -eq 600 -and $batch.conditionSummary[0].cachedInputTokens -eq 480 -and $batch.conditionSummary[0].firstTurn.inputTokens -eq 200 -and $batch.conditionSummary[0].followUps.inputTokens -eq 400) 'Per-turn usage aggregated exactly once; startup and follow-ups separated'
                foreach ($c in $batch.conversations) {
                    Check ($c.turns.Count -eq 3 -and $c.pairValidated) 'All three turns remain in one validated conversation'
                    $first=Get-Content -LiteralPath (Join-Path $c.workspace 'invocation-1.json') -Raw | ConvertFrom-Json
                    $second=Get-Content -LiteralPath (Join-Path $c.workspace 'invocation-2.json') -Raw | ConvertFrom-Json
                    Check ($first -notcontains 'resume' -and $second -contains $c.sessionId) 'Follow-up resumes the exact captured ID'
                }
            } else {
                Check ($LASTEXITCODE -eq 1 -and $batch.pairs.Count -eq 0) "$mode cannot contribute savings"
                $status=switch($mode){incorrect{'incorrect'}incomplete{'incomplete'}invalid{'invalid'}needsReview{'needsReview'}wrong-session{'executionFailure'}execution{'executionFailure'}schema{'incomplete'}timeout{'timeout'}deadline{'timeout'}mutation{'invalid'}}
                Check (@($batch.conversations | Where-Object status -ne $status).Count -eq 0) "$mode conversation outcomes are retained"
                Check ((Get-Content -LiteralPath (Join-Path $out 'report.md') -Raw).Contains('N/A — no correct validated pairs')) "$mode zero-pair results are explicit"
                if ($mode -in @('incorrect','incomplete')) { Check (@($batch.conversations | Where-Object { $_.turns.Count -ne 3 }).Count -eq 0) 'Wrong answers continue without corrective feedback' }
                if ($mode -eq 'invalid') { Check ($batch.conversations[0].turns[0].answerGrade -eq 'incorrect' -and $batch.conversations[0].turns.Count -eq 1) 'Answer diagnostics survive invalid runs without overriding isolation' }
                if ($mode -eq 'wrong-session') { Check ($batch.conversations[0].turns.Count -eq 2) 'Bad resume aborts remaining turns' }
                if ($mode -eq 'deadline') { Check (@($batch.conversations | Where-Object { $_.turns.Count -ge 3 }).Count -eq 0) 'Conversation deadline bounds otherwise successful turns' }
                if ($mode -eq 'schema') { Check ($batch.conversations[0].turns[0].answerDiagnostics[-1].reason -eq 'invalidAnswerShape') 'Unexpected answer shape has an explicit diagnostic' }
                if ($mode -eq 'mutation') { Check ($batch.conversations.Count -eq 1 -and -not $batch.conversations[0].pairValidated) 'Changed input stops batch and invalidates unpaired conversation' }
            }
        }
        $installed=Join-Path $fixture 'installed'
        [void][IO.Directory]::CreateDirectory($installed)
        & (Join-Path $PSScriptRoot '../scripts/install-agent-skill.ps1') -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $installed
        foreach ($name in @('prepare-unity-workflow-benchmark.ps1','invoke-unity-workflow-benchmark.ps1','unity-workflow-benchmark.psm1')) {
            Check (Test-Path -LiteralPath (Join-Path $installed ".agents/skills/unity-scene-context/scripts/$name")) "Installation includes $name"
        }
    }
    Write-Host "Workflow benchmark checks passed ($assertions assertions)."
} finally {
    Remove-Item Env:USC_WORKFLOW_TEST_MODE -ErrorAction SilentlyContinue
    $resolved=[IO.Path]::GetFullPath($fixture)
    if (-not $resolved.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture escaped temp root' }
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
}
