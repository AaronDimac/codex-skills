#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$helpers=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $helpers 'agent-platform.psm1') -DisableNameChecking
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
    $gitConfigHash=Get-BenchmarkHash (Join-Path $root '.git/config')
    $globalGitConfig=Get-BenchmarkStateFingerprint @(& git config --global --list --show-origin)
    $schema=@{type='object';additionalProperties=$false;required=@('answer','facts');properties=@{answer=@{type='string'};facts=@{type='object';additionalProperties=$false;required=@('value','listeners','action');properties=@{value=@{type='string'};listeners=@{type='array';items=@{type='string'}};action=@{type='string'}}}}}
    $schema.description='Response with prose and facts.'
    $schema.properties.answer.description='Normal prose, retained but unscored.'
    $schema.properties.facts.description='Only the declared structured representations.'
    $schema.properties.facts.properties.value.description='Exact serialized numeric string, without units or labels.'
    $schema.properties.facts.properties.listeners.description='Complete listener list in serialized order.'
    $schema.properties.facts.properties.listeners.items.description='Bare serialized listener value.'
    $schema.properties.facts.properties.action.description='Action name without explanatory prose.'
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
    $pack=@{workflowProtocolVersion=3;workflowAnswerContractVersion=2;repositoryRoot=(Get-WorkflowBenchmarkRepository $root);inputPaths=@('Assets/Main.unity');revisions=@((& git -C $root rev-parse HEAD).Trim());scenarios=@(@{id='inspection';assetPaths=@('Assets/Main.unity');brief='Saved scene inspection.';turns=@($turn,$turn,$turn)},@{id='comparison';assetPaths=@('Assets/Main.unity');brief='Compare left to right, preserving changes already present on the right.';turns=@($turn,$turn,$turn)})}
    $contract=@(Get-WorkflowBenchmarkContract $schema)
    Check (($contract -join "`n").Contains('/facts/listeners/*')) 'Contract includes collection item descriptions'
    Assert-WorkflowBenchmarkSchemaPointer $schema '/facts/listeners/0'
    $escaped=@{type='object';properties=@{'facts'=@{type='object';properties=@{'a/b~c'=@{type='string'}}}}}
    Assert-WorkflowBenchmarkSchemaPointer $escaped '/facts/a~1b~0c'
    $rejected=$false;try { Assert-WorkflowBenchmarkSchemaPointer $escaped '/facts/a~2b' } catch { $rejected=$true }
    Check $rejected 'Malformed JSON pointer escapes are rejected'
    foreach ($case in @('old','description','itemDescription','pointer','nestedPointer')) {
        $broken=($pack | ConvertTo-Json -Depth 90 | ConvertFrom-Json -AsHashtable)
        $broken.inputs=@{'Assets/Main.unity'=(Get-BenchmarkHash $asset)}
        switch ($case) {
            old { $broken.workflowProtocolVersion=1 }
            description { $broken.scenarios[0].turns[0].responseSchema.properties.facts.properties.value.Remove('description') }
            itemDescription { $broken.scenarios[0].turns[0].responseSchema.properties.facts.properties.listeners.items.Remove('description') }
            pointer { $broken.scenarios[0].turns[0].checks[0].pointer='/facts/unknown' }
            nestedPointer { $broken.scenarios[0].turns[0].checks[0].pointer='/facts/listeners/noIndex' }
        }
        $rejected=$false;try { Assert-WorkflowBenchmarkPack $broken $root } catch { $rejected=$true }
        Check $rejected "$case fails preparation before model use"
    }
    foreach ($case in @(
        @('id','790680768','&790680768'), @('id','790680768','fileID: 790680768'),
        @('type','NarrationCue','MonoBehaviour'), @('path','Assets/Audio/Clip.wav','Clip.wav'),
        @('mode','1','Void'), @('callState','2','RuntimeOnly'), @('method','Teleport','Teleport()'),
        @('source','revision','pinned revision'), @('targetID','2080759894','2080759893')
    )) {
        $formatTurn=@{checks=@((New-Check $case[0] ('/facts/'+$case[0]) $case[1]))}
        $formatted=@{facts=@{}};$formatted.facts[$case[0]]=$case[2]
        Check ((Get-WorkflowBenchmarkEvaluation $formatTurn $formatted).status -eq 'incorrect') "$($case[0]) exact representation stays strict"
        $formatted.facts[$case[0]]=$case[1]
        Check ((Get-WorkflowBenchmarkEvaluation $formatTurn $formatted).status -eq 'correct') "$($case[0]) declared representation passes"
    }
    $ordered=@{checks=@((New-Check 'records' '/facts/records' @(@{targetID='1';method='Teleport'},@{targetID='2';method='Play'})))}
    $nested=Get-WorkflowBenchmarkEvaluation $ordered @{facts=@{records=@(@{targetID='wrong';method='Teleport()'},@{targetID='2';method='Play'})}}
    Check ($nested.checks.Count -eq 1 -and $nested.diagnostics.Count -eq 1 -and $nested.diagnostics[0].details.Count -eq 2) 'Nested differences do not inflate failed checks'
    Check (@($nested.diagnostics[0].details.pointer) -contains '/facts/records/0/method') 'Ordered records identify differing field by nested pointer'
    $roundTrip=$nested | ConvertTo-Json -Depth 90 | ConvertFrom-Json -AsHashtable
    Check ($roundTrip.diagnostics[0].details[0].expected -eq 'Teleport' -or $roundTrip.diagnostics[0].details[1].expected -eq 'Teleport') 'Nested expected and actual values survive JSON serialization'
    $ordered.checks[0].comparison='unordered'
    $inventory=Get-WorkflowBenchmarkEvaluation $ordered @{facts=@{records=@(@{targetID='2';method='Play'},@{targetID='wrong';method='Teleport'})}}
    Check ($inventory.diagnostics.Count -eq 1 -and $inventory.diagnostics[0].details.Count -eq 2) 'Inventory diagnostics identify unmatched expected and actual entries'
    Check ($inventory.diagnostics[0].details[0].expectedIndex -eq 0) 'Unmatched inventory entry identifies expected index'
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
    $previous=$null
    foreach ($counters in @(@(100,80,20),@(260,200,55),@(490,380,90))) {
        @(@{type='thread.started';thread_id=$session},@{type='turn.completed';usage=@{input_tokens=$counters[0];cached_input_tokens=$counters[1];output_tokens=$counters[2];reasoning_output_tokens=($counters[2]-10)}}) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -LiteralPath $log
        $telemetry=Get-WorkflowBenchmarkTelemetry $log @() $fixture $previous
        Check (-not $telemetry.telemetryFailed -and $telemetry.cumulativeUsage.input_tokens -eq $counters[0]) 'Raw cumulative usage retained'
        $expected=if ($previous) { $counters[0]-$previous.cumulativeUsage.input_tokens } else { $counters[0] }
        Check ($telemetry.usage.input_tokens -eq $expected) 'Three-turn counters yield per-turn increments'
        Check ($telemetry.usage.reasoning_output_tokens -eq $(if ($previous) { $counters[2]-10-$previous.cumulativeUsage.reasoning_output_tokens } else { $counters[2]-10 })) 'Reasoning counters are differenced without adding them to output'
        $previous=$telemetry
    }
    $fresh=Get-WorkflowBenchmarkTelemetry $log @() $fixture $null
    Check ($fresh.usage.input_tokens -eq 490) 'Fresh session has no preceding conversation deduction'
    $negativeGlob='rg -n --glob "!Assets/Editor/AgentContext/**" needle Assets'
    Check ((Get-BenchmarkAuditCommand $negativeGlob) -notmatch 'AgentContext') 'Audit recognizes a literal rg exclusion'
    Check ((Get-BenchmarkAuditCommand "$negativeGlob; Get-Content Assets/Editor/AgentContext/Sample.cs") -match 'Get-Content Assets/Editor/AgentContext') 'An exclusion does not mask a separate positive read'
    Check ((Get-BenchmarkAuditCommand 'rg --glob "Assets/Editor/AgentContext/**" needle Assets') -match 'AgentContext') 'Positive rg globs remain visible to the audit'
    Check ((Get-BenchmarkAuditCommand 'rg -- --glob "!Assets/Editor/AgentContext/**"') -match 'AgentContext') 'Arguments past the option terminator are not treated as exclusion flags'
    $displayedGlob=@'
"C:\\Program Files\\PowerShell\\7\\pwsh.exe" -Command "rg -n \"method|class\" Assets --glob '*.cs' --glob '"'!Assets/Editor/AgentContext/**'"'"
'@
    Check ((Get-BenchmarkAuditCommand $displayedGlob) -notmatch 'AgentContext') 'Codex display quoting and trailing rg exclusions do not invalidate a dry worker'
    $displayedPositive=$displayedGlob.Insert($displayedGlob.LastIndexOf('"'),'; Get-Content Assets/Editor/AgentContext/Sample.cs')
    Check ((Get-BenchmarkAuditCommand $displayedPositive) -match 'Get-Content Assets/Editor/AgentContext') 'A display-quoted exclusion cannot mask a separate positive read'
    @(@{type='thread.started';thread_id=$session},
      @{type='item.completed';item=@{type='command_execution';command='rg over-limit';aggregated_output=('é' * 32768)}},
      @{type='item.completed';item=@{type='command_execution';command='rg within-limit';aggregated_output=('x' * 65535)}},
      @{type='turn.completed';usage=@{input_tokens=100;output_tokens=20;cached_input_tokens=80}}) |
        ForEach-Object { $_ | ConvertTo-Json -Depth 8 -Compress } | Set-Content -LiteralPath $log
    $largeOutput=Get-WorkflowBenchmarkTelemetry $log @() $fixture $null
    Check ($largeOutput.largeToolOutputs.Count -eq 1 -and $largeOutput.largeToolOutputs[0].outputBytes -eq 65536 -and -not $largeOutput.wholeAssetReads.Count) 'Large-output diagnostics count UTF-8 bytes and include broad searches'
    $sampleSkill=Join-Path $fixture 'payload-check'
    [void][IO.Directory]::CreateDirectory($sampleSkill)
    $missingSkill=$false
    try { Get-WorkflowBenchmarkPayload $sampleSkill } catch { $missingSkill=$true }
    Check $missingSkill 'A worker payload with no readable entry point fails verification'
    [IO.File]::WriteAllText((Join-Path $sampleSkill 'SKILL.md'),'original')
    $originalPayload=Get-WorkflowBenchmarkPayload $sampleSkill
    [IO.File]::WriteAllText((Join-Path $sampleSkill 'SKILL.md'),'changed')
    Check (-not (Test-WorkflowBenchmarkEqual (Get-WorkflowBenchmarkPayload $sampleSkill) $originalPayload)) 'Payload verification detects copied skill drift'
    foreach ($usage in @(@{input_tokens=400;cached_input_tokens=380;output_tokens=100},@{input_tokens=500;output_tokens=100},@{input_tokens=500;cached_input_tokens=450;output_tokens=100},@{input_tokens='bad';cached_input_tokens=0;output_tokens=100},@{input_tokens=500.5;cached_input_tokens=380;output_tokens=100})) {
        @(@{type='thread.started';thread_id=$session},@{type='turn.completed';usage=$usage}) | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content -LiteralPath $log
        $bad=Get-WorkflowBenchmarkTelemetry $log @() $fixture $previous
        Check ($bad.telemetryFailed -and $null -eq $bad.usage -and $null -ne $bad.cumulativeUsage) 'Reset, missing, inconsistent, or malformed counters retain evidence without estimated usage'
    }
    $config=@{shell_environment_policy=@{set=@{GIT_CONFIG_COUNT='1';GIT_CONFIG_KEY_0='core.quotePath';GIT_CONFIG_VALUE_0='false';KEEP_SETTING='untouched'}}}
    $trust=New-WorkflowBenchmarkGitEnvironment $pack.repositoryRoot $config
    Check ($trust.GIT_CONFIG_COUNT -eq '2' -and $trust.GIT_CONFIG_KEY_0 -eq 'core.quotePath' -and $trust.GIT_CONFIG_VALUE_0 -eq 'false' -and $trust.GIT_CONFIG_KEY_1 -eq 'safe.directory' -and $trust.GIT_CONFIG_VALUE_1 -ceq $pack.repositoryRoot.Replace('\','/')) 'Exact trust appends to existing process Git configuration'
    Check ($config.shell_environment_policy.set.KEEP_SETTING -eq 'untouched' -and $config.shell_environment_policy.set.GIT_CONFIG_COUNT -eq '1') 'Git environment construction does not mutate configuration'
    $config.shell_environment_policy.include_only=@('PATH')
    $rejected=$false;try { $null=New-WorkflowBenchmarkGitEnvironment $root $config } catch { $rejected=$true };Check $rejected 'Filtered Git trust fails preparation'
    $config.shell_environment_policy.Remove('include_only')
    $nestedProject=Join-Path $root 'Nested'
    foreach ($name in @('Assets','Packages','ProjectSettings')) { [void][IO.Directory]::CreateDirectory((Join-Path $nestedProject $name)) }
    Check ((Get-WorkflowBenchmarkRepository $nestedProject) -ceq $pack.repositoryRoot) 'Nested project trusts the repository root'
    $prompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $pack.scenarios[0].turns[0] 'Always use MCP.' 'baseline' 'excluded' 1
    $skillPrompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $pack.scenarios[0].turns[0] 'Always use MCP.' 'skill' 'included' 1 @{path='C:/pinned/unity.exe'}
    Check (($prompt.Split('Public answer contract')[1]) -ceq ($skillPrompt.Split('Public answer contract')[1])) 'Both conditions receive identical public contracts and questions'
    Check ($skillPrompt.Contains('C:/pinned/unity.exe') -and -not $prompt.Contains('C:/pinned/unity.exe')) 'Only treatment receives the selected dependency path'
    $blockedInventory=$false
    try { Assert-WorkflowBenchmarkToolInventory @{config=@{mcp_servers=@{extra=@{}}};skills=@()} baseline } catch { $blockedInventory=$true }
    Check $blockedInventory 'An MCP with implicit enablement fails the control inventory check'
    $secretTurn=$pack.scenarios[0].turns[0] | ConvertTo-Json -Depth 90 | ConvertFrom-Json -AsHashtable
    $secretTurn.checks[0].expected='PRIVATE_EXPECTATION_SENTINEL'
    $secretTurn.checks[0].evidence[0].quote='PRIVATE_EVIDENCE_SENTINEL'
    $secretTurn.checks[0].reviewReason='PRIVATE_REVIEW_SENTINEL'
    $secretPrompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $secretTurn '' 'baseline' 'excluded' 1
    Check ($secretPrompt -notmatch 'PRIVATE_.*_SENTINEL') 'Private checks cannot leak through contract generation'
    Check ($prompt.Contains('saved = saved working-tree bytes; staged = Git index bytes; revision = pinned Git revision bytes')) 'Public provenance vocabulary does not select the expected label'
    Check ($prompt.IndexOf('Benchmark instruction precedence reminder:') -gt $prompt.IndexOf('Always use MCP.')) 'Precedence follows repository instructions'
    Check (-not $prompt.Contains('  count: 7') -and -not $prompt.Contains('Ambiguous source identity')) 'Private expectations and evidence never reach worker prompt'
    $liveTreatmentPrompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $secretTurn '' skill 'skill' 1 @{path='pinned'} -LiveEditor
    $liveControlPrompt=New-WorkflowBenchmarkPrompt $root $pack.scenarios[0] $secretTurn '' baseline 'excluded' 1 -LiveEditor
    Check ($liveTreatmentPrompt.Contains('Follow its live Editor workflow') -and $liveTreatmentPrompt.Contains('Do not switch to YAML') -and $liveTreatmentPrompt -notmatch 'PRIVATE_.*_SENTINEL') 'Live treatment uses its Editor workflow without private evidence'
    Check ($liveControlPrompt.Contains('Use the saved project YAML') -and $liveControlPrompt.Contains('Do not use the Editor') -and -not $liveControlPrompt.Contains('Use the unity-scene-context skill at')) 'Live comparison keeps the control dry'
    $bridge=Join-Path $fixture 'responses'
    [void][IO.Directory]::CreateDirectory($bridge)
    $seen=[Collections.Generic.HashSet[string]]::new()
    $null=$seen.Add('old.response.json')
    foreach ($id in @('old','current','cached','status','other','dirty')) {
        $operation=if ($id -eq 'status') { 'editorStatus' } else { 'objectDetails' }
        $session=if ($id -eq 'other') { 'other-session' } else { 'selected-session' }
        $provenance=if ($id -eq 'cached') { 'cached' } else { 'live' }
        $content=@{path='Assets/Main.unity';dirty=($id -eq 'dirty')}
        Write-BenchmarkJson (Join-Path $bridge "$id.response.json") @{schemaVersion='3.0';projectPath=$root;editorSessionId=$session;success=$true;provenance=$provenance;activeSceneIsDirty=$false;request=@{requestId=$id;operation=$operation};contentIdentities=@($content)}
    }
    $observations=@(Get-WorkflowBenchmarkEditorResponses $bridge $seen $root 'selected-session' @('Assets/Main.unity'))
    Check ((@($observations | Where-Object eligible | ForEach-Object requestId) -join ',') -ceq 'cached,current') 'Live evidence counts only new successful asset responses from the selected Editor session'
    Check (@($observations | Where-Object dirty).Count -eq 1 -and -not @(Get-WorkflowBenchmarkEditorResponses $bridge $seen $root 'selected-session' @('Assets/Main.unity')).Count) 'Dirty evidence is detected and observed responses are never reused as new'
    $pack.scenarios[1].assetPaths+=@('Assets/Historical/Old.prefab')
    $parentInstructions = Join-Path $fixture 'AGENTS.md'
    Set-Content -LiteralPath $parentInstructions -Value 'Instructions outside the fixture repository.'
    $snapshot=Get-WorkflowBenchmarkSnapshot $root $pack $packPath (Split-Path $helpers)
    Check ($snapshot.instructions.Contains((ConvertTo-AgentFullPath (Join-Path $root 'Assets/Historical/AGENTS.md')))) 'Historical asset scopes include applicable repository instructions'
    Check (-not $snapshot.instructions.Contains((ConvertTo-AgentFullPath $parentInstructions))) 'Instructions outside the Git root are excluded'
    $repositoryPrefix = (ConvertTo-AgentFullPath $root) + [IO.Path]::DirectorySeparatorChar
    Check (@($snapshot.instructions.Keys | Where-Object { -not (ConvertTo-AgentFullPath $_).StartsWith($repositoryPrefix,(Get-AgentPathComparison)) }).Count -eq 0) 'Repository instructions stop at the canonical Git root'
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
        Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -DisableNameChecking
        $codexHome=Join-Path $fixture 'codex-home'
        [void][IO.Directory]::CreateDirectory($codexHome)
        [IO.File]::WriteAllLines((Join-Path $codexHome 'config.toml'),@('[windows]','sandbox = "elevated"'))
        $fakeUnity=Join-Path $fixture 'unity.exe'
        New-FixtureExecutable -Source 'System.Console.WriteLine("1.2.0");' -OutputPath $fakeUnity
        Write-BenchmarkJson (Join-Path $root 'Packages/manifest.json') @{dependencies=@{'com.unity.pipeline'='1.0.1'}}
        Write-BenchmarkJson (Join-Path $root 'Packages/packages-lock.json') @{dependencies=@{'com.unity.pipeline'=@{version='1.0.1';depth=0;source='registry'}}}
        $harnessArgs=@('-BenchmarkCodexHome',$codexHome,'-UnityCliPath',$fakeUnity)
        $fake=Join-Path $fixture 'fake-codex.ps1'
        [IO.File]::WriteAllText($fake,@'
$ErrorActionPreference='Stop'
if ($args[0] -eq '--version') { 'codex-cli workflow-fixture';exit 0 }
if ($env:CODEX_WINDOWS_REGISTERED_CORE -or $env:CODEX_WINDOWS_SANDBOX_PACKAGE_FAMILY -or $env:CODEX_APP_TOOLS_PIPE_PATH -or $env:CODEX_APP_RUNTIME_CLI_PATH) { throw 'Worker inherited Desktop routes' }
if ($args[0] -eq 'sandbox') {
    if ($env:USC_WORKFLOW_TEST_MODE -eq 'probe-failure') { [Console]::Error.WriteLine('fatal: dubious ownership of repository');exit 3 }
    $trustIndex=[int]$env:GIT_CONFIG_COUNT-1
    if ($args -notcontains 'sandbox_mode="workspace-write"' -or $args -notcontains 'windows.sandbox="elevated"' -or [Environment]::GetEnvironmentVariable("GIT_CONFIG_KEY_$trustIndex") -ne 'safe.directory') { throw 'Probe missing worker restrictions or trust' }
    $start=[array]::IndexOf($args,'--')+1
    & $args[$start] @($args[($start+1)..($args.Count-1)])
    exit $LASTEXITCODE
}
if ($args[0] -eq 'app-server') {
    while ($line=[Console]::ReadLine()) {
        $request=$line|ConvertFrom-Json -AsHashtable
        if (-not $request.ContainsKey('id')) {continue}
        if ($env:USC_WORKFLOW_TEST_MODE -eq 'preflight' -and $request.method -in @('model/list','account/read')) { throw 'Preflight attempted account or model discovery' }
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
if ($env:USC_WORKFLOW_TEST_MODE -eq 'preflight') { throw 'Preflight attempted to start a conversation' }
foreach ($setting in @('--ignore-user-config','--ignore-rules','features.memories=false','features.multi_agent=false','features.plugins=false','project_doc_max_bytes=0','approval_policy="never"','model="gpt-6-luna"','model_reasoning_effort="high"')) {
    if ($args -notcontains $setting) { throw "Missing persisted isolation setting: $setting" }
}
$trustIndex=[int]$env:GIT_CONFIG_COUNT-1
if ($args -notcontains ("shell_environment_policy.set.GIT_CONFIG_VALUE_$trustIndex="+([Environment]::GetEnvironmentVariable("GIT_CONFIG_VALUE_$trustIndex") | ConvertTo-Json -Compress))) { throw 'Missing explicit tool environment trust on start/resume' }
$prompt=[Console]::In.ReadToEnd()
if ($args -contains '--ephemeral') {
    @{type='thread.started';thread_id=[guid]::NewGuid().ToString()} | ConvertTo-Json -Compress
    if ($env:USC_WORKFLOW_TEST_MODE -ne 'smoke-failure') {
        $result=& './worker-smoke.ps1'
        @{type='item.completed';item=@{type='command_execution';command="& './worker-smoke.ps1'";exit_code=0;aggregated_output=$result}} | ConvertTo-Json -Depth 8 -Compress
    }
    @{type='turn.completed';usage=@{input_tokens=50;cached_input_tokens=0;output_tokens=10}} | ConvertTo-Json -Compress
    exit 0
}
if ($args -contains '--last') { throw 'Unsafe resume selection' }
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
if ($env:USC_WORKFLOW_TEST_MODE -eq 'multiple') { $answer.facts.value='wrong';$answer.facts.listeners=@('two','one') }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'incomplete') { $answer.facts.Remove('value') }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'invalid') { '{"type":"item.completed","item":{"type":"mcp_tool_call"}}';$answer.facts.value='wrong' }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'wrong-session' -and $state.turn -eq 2) { $state.id=[guid]::NewGuid().ToString() }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'execution' -and $state.turn -eq 2) { exit 4 }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'schema') { $answer.extra='unexpected' }
$answerIndex=[array]::IndexOf($args,'--output-last-message')+1
$answer|ConvertTo-Json -Depth 10|Set-Content -LiteralPath $args[$answerIndex]
if ($env:USC_WORKFLOW_TEST_MODE -eq 'malformed') { '{broken' | Set-Content -LiteralPath $args[$answerIndex] }
@{type='thread.started';thread_id=$state.id}|ConvertTo-Json -Compress
if ($prompt.Contains('Use the unity-scene-context skill at')) { foreach ($response in @('{"serializedAnalysisVersion":"1.0","success":true,"coverage":"complete","cliVersion":"1.1.0"}', '{"serializedAnalysisVersion":"1.0","success":true,"coverage":"partial"}', '{"serializedAnalysisVersion":"1.0","success":false,"coverage":"incomplete"}', '{"serializedAnalysisVersion":"1.0","success":true,"coverage":"incomplete"}', '{}', '{} {}')) {
    @{type='item.completed';item=@{type='command_execution';command='synthetic observation';aggregated_output=$response}} | ConvertTo-Json -Compress
} }
$usage=@{input_tokens=@(100,260,490)[$state.turn-1];cached_input_tokens=@(80,200,380)[$state.turn-1];output_tokens=@(20,55,90)[$state.turn-1]}
if ($env:USC_WORKFLOW_TEST_MODE -eq 'missing-counter' -and $state.turn -eq 2) { $usage.Remove('output_tokens') }
if ($env:USC_WORKFLOW_TEST_MODE -eq 'reset-counter' -and $state.turn -eq 2) { $usage.input_tokens=90 }
@{type='turn.completed';usage=$usage}|ConvertTo-Json -Compress
'@)
        $shell=(Get-Process -Id $PID).Path
        $launcher=Join-Path $helpers 'invoke-unity-workflow-benchmark.ps1'
        $env:USC_WORKFLOW_TEST_MODE='preflight'
        $preflightOut=Join-Path $fixture 'preflight-only'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 $packHash -CodexPath $fake -OutputDirectory $preflightOut -Repeats 1 -PreflightOnly @harnessArgs
        $preflightExit=$LASTEXITCODE
        $preflight=Get-Content -LiteralPath (Join-Path $preflightOut 'report.json') -Raw | ConvertFrom-Json -AsHashtable
        Check ($preflightExit -eq 0 -and $preflight.status -eq 'preflightPassed' -and $preflight.conversations.Count -eq 0 -and $preflight.gitProbes.Count -eq 4) 'Preflight passes all scheduled workers without starting any conversations'
        $liveOut=Join-Path $fixture 'live-offline'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 $packHash -CodexPath $fake -OutputDirectory $liveOut -Repeats 1 -PreflightOnly -LiveEditor @harnessArgs
        $liveExit=$LASTEXITCODE
        $liveReport=Get-Content -LiteralPath (Join-Path $liveOut 'report.json') -Raw | ConvertFrom-Json -AsHashtable
        Check ($liveExit -eq 2 -and $liveReport.status -eq 'preparationFailed' -and $liveReport.gitProbes.Count -eq 0 -and $liveReport.smokes.Count -eq 0 -and $liveReport.error) 'Live preflight fails before spawning workers when the bridge is unavailable'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 ('0'*64) -CodexPath $fake -OutputDirectory (Join-Path $fixture 'unreviewed') -Repeats 1 @harnessArgs
        Check ($LASTEXITCODE -eq 2 -and -not (Test-Path -LiteralPath (Join-Path $fixture 'unreviewed'))) 'Review hash mismatch stops before model discovery or output creation'
        $reviewPack=Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json -AsHashtable
        foreach ($scenario in $reviewPack.scenarios) { foreach ($t in $scenario.turns) { $t.checks[0].reviewReason='Expected identity needs manual review' } }
        $reviewPath=Join-Path $prepared 'needs-review.json';Write-BenchmarkJson $reviewPath $reviewPack
        $env:USC_WORKFLOW_TEST_MODE='probe-failure'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 $packHash -CodexPath $fake -OutputDirectory (Join-Path $fixture 'probe-failure') -Repeats 1 @harnessArgs
        $blocked=Get-Content -LiteralPath (Join-Path $fixture 'probe-failure/report.json') -Raw | ConvertFrom-Json -AsHashtable
        Check ($LASTEXITCODE -eq 2 -and $blocked.conversations.Count -eq 0 -and $blocked.error.Contains('dubious ownership')) 'Failed non-model sandbox probe stops before all workers with actionable evidence'
        $env:USC_WORKFLOW_TEST_MODE='smoke-failure'
        $smokeOut=Join-Path $fixture 'smoke-failure'
        & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $packPath -ReviewedScenarioSha256 $packHash -CodexPath $fake -OutputDirectory $smokeOut -Repeats 1 @harnessArgs
        $smokeExit=$LASTEXITCODE
        $blocked=Get-Content -LiteralPath (Join-Path $smokeOut 'report.json') -Raw | ConvertFrom-Json -AsHashtable
        Check ($smokeExit -eq 2 -and $blocked.gitProbes.Count -eq 4 -and $blocked.conversations.Count -eq 0 -and $blocked.smokes.Count -eq 1 -and -not $blocked.smokes[0].passed) 'A failed model smoke stops every measured conversation even when direct probes pass'
        foreach ($mode in @('correct','incorrect','incomplete','invalid','needsReview','wrong-session','execution','schema','malformed','multiple','missing-counter','reset-counter','timeout','deadline','mutation')) {
            $env:USC_WORKFLOW_TEST_MODE=$mode
            $out=Join-Path $fixture "report-$mode"
            $timeout=if ($mode -eq 'timeout') { 1 } else { 10 }
            $conversationTimeout=if ($mode -eq 'deadline') { 2 } else { 20 }
            $activePack=if ($mode -eq 'needsReview') { $reviewPath } else { $packPath }
            & $shell -NoProfile -File $launcher -UnityProjectRoot $root -ScenarioPath $activePack -ReviewedScenarioSha256 (Get-BenchmarkHash $activePack) -CodexPath $fake -OutputDirectory $out -Repeats 1 -TimeoutSeconds $timeout -ConversationTimeoutSeconds $conversationTimeout @harnessArgs
            $batch=Get-Content -LiteralPath (Join-Path $out 'report.json') -Raw | ConvertFrom-Json -AsHashtable
            $expectedConversations=if ($mode -eq 'mutation') { 1 } else { 4 }
            Check ($batch.conversations.Count -eq $expectedConversations) "$mode completes exactly the intended conversation schedule"
            if ($mode -eq 'correct') {
                Check ((Get-Content -LiteralPath (Join-Path $out 'report.md') -Raw).Contains('n=2')) 'Savings show contributing pair sample size'
                Check ($LASTEXITCODE -eq 0 -and $batch.pairs.Count -eq 2) 'Correct conversations produce two validated pairs'
                Check ($batch.pairs[0].tokenSavingsPercent -eq 0) 'Equal cumulative totals preserve successful-pair savings'
                Check ($batch.benchmarkReportVersion -eq 7 -and $batch.workflowProtocolVersion -eq 3 -and $batch.workflowAnswerContractVersion -eq 2) 'Workflow reports distinguish the isolated dependency experiment'
                Check ($batch.smokes.Count -eq 2 -and @($batch.smokes | Where-Object passed).Count -eq 2) 'Both model smoke checks pass and are recorded separately'
                Check ($batch.pairedInputTokens.baseline -eq 980 -and $batch.pairedInputTokens.skill -eq 980 -and $batch.pairedInputTokens.savingsPercent -eq 0) 'Paired aggregate excludes smoke usage'
                Check ($batch.pairs[0].baseline.uncachedInputTokens -eq 110 -and $batch.pairs[0].skill.uncachedInputTokens -eq 110 -and $batch.pairs[0].skill.toolOutputBytes -gt 0) 'Paired diagnostics distinguish uncached input and tool output size'
                Check (@($batch.conversations.sessionId | Sort-Object -Unique).Count -eq 4) 'Fresh conversations are isolated'
                Check ($batch.conversations[0].condition -eq 'baseline' -and $batch.conversations[2].condition -eq 'skill') 'Condition order alternates'
                Check ($batch.conditionSummary[0].inputTokens -eq 980 -and $batch.conditionSummary[0].cachedInputTokens -eq 760 -and $batch.conditionSummary[0].firstTurn.inputTokens -eq 200 -and $batch.conditionSummary[0].followUps.inputTokens -eq 780) 'Cumulative usage is differenced once; startup and follow-ups separated'
                Check ($batch.conditionSummary[0].helperResponses.complete -eq 0 -and $batch.conditionSummary[1].helperResponses.complete -eq 6 -and $batch.conditionSummary[1].helperResponses.partial -eq 6 -and $batch.conditionSummary[1].helperResponses.failedIncomplete -eq 12 -and $batch.conditionSummary[1].helperResponses.unknown -eq 12) 'Helper diagnostics appear on treatment only'
                Check ($batch.conditionSummary[1].observedUnityCliVersions -contains '1.1.0' -and $batch.unityDependencies.pipelineVersion -eq '1.0.1') 'Reports distinguish pinned dependencies from observed helper CLI versions'
                Check ($batch.conditionSummary[0].workerMs -eq ($batch.conversations | Where-Object condition -eq baseline | ForEach-Object { $_.turns.elapsedMs } | Measure-Object -Sum).Sum) 'Worker timing includes each process exactly once, independent of token deltas'
                foreach ($c in $batch.conversations) {
                    Check ($c.turns.Count -eq 3 -and $c.pairValidated) 'All three turns remain in one validated conversation'
                    Check ($c.turns[2].telemetry.cumulativeUsage.input_tokens -eq 490 -and $c.turns[2].telemetry.usage.input_tokens -eq 230 -and $c.turns[1].telemetry.usage.cached_input_tokens -eq 120) 'Per-turn raw counters and cached deltas survive reporting'
                    $first=Get-Content -LiteralPath (Join-Path $c.workspace 'invocation-1.json') -Raw | ConvertFrom-Json
                    $second=Get-Content -LiteralPath (Join-Path $c.workspace 'invocation-2.json') -Raw | ConvertFrom-Json
                    Check ($first -notcontains 'resume' -and $second -contains $c.sessionId) 'Follow-up resumes the exact captured ID'
                }
                $sourceDigest=Get-BenchmarkHash (Join-Path $out 'report.json')
                $replayDir=Join-Path $fixture 'replayed-correct'
                & (Join-Path $helpers 'replay-unity-workflow-benchmark.ps1') -RunDirectory $out -OutputDirectory $replayDir
                $replay=Get-Content -LiteralPath (Join-Path $replayDir 'report.json') -Raw | ConvertFrom-Json -AsHashtable
                Check ($replay.pairs.Count -eq 2 -and $replay.pairedInputTokens.baseline -eq 980 -and (Get-BenchmarkHash (Join-Path $out 'report.json')) -ceq $sourceDigest) 'Offline replay reproduces the scores and preserves the original'
            } else {
                Check ($LASTEXITCODE -eq 1 -and $batch.pairs.Count -eq 0) "$mode cannot contribute savings"
                $status=switch($mode){incorrect{'incorrect'}multiple{'incorrect'}incomplete{'incomplete'}invalid{'invalid'}needsReview{'needsReview'}wrong-session{'executionFailure'}execution{'executionFailure'}missing-counter{'executionFailure'}reset-counter{'executionFailure'}schema{'incomplete'}malformed{'incomplete'}timeout{'timeout'}deadline{'timeout'}mutation{'invalid'}}
                Check (@($batch.conversations | Where-Object status -ne $status).Count -eq 0) "$mode conversation outcomes are retained"
                Check ((Get-Content -LiteralPath (Join-Path $out 'report.md') -Raw).Contains('N/A — no correct validated pairs')) "$mode zero-pair results are explicit"
                if ($mode -in @('incorrect','incomplete')) { Check (@($batch.conversations | Where-Object { $_.turns.Count -ne 3 }).Count -eq 0) 'Wrong answers continue without corrective feedback' }
                if ($mode -eq 'multiple') {
                    $t=$batch.conversations[0].turns[0]
                    Check ($t.answerDiagnostics.Count -eq 2 -and @($t.checks | Where-Object { -not $_.passed }).Count -eq 2) 'Multiple failures keep check-level pass counts'
                    Check ($t.answerDiagnostics[1].details.Count -eq 2 -and $t.answerDiagnostics[1].details[0].pointer -eq '/facts/listeners/0') 'Serialized batch retains nested array diagnostics'
                    $markdown=Get-Content -LiteralPath (Join-Path $out 'report.md') -Raw
                    Check ($markdown.Contains('/facts/listeners/0') -and $markdown.Contains('does not establish a factual misunderstanding')) 'Report gives actionable nested details without diagnosing misunderstanding'
                }
                if ($mode -eq 'invalid') { Check ($batch.conversations[0].turns[0].answerGrade -eq 'incorrect' -and $batch.conversations[0].turns.Count -eq 1) 'Answer diagnostics survive invalid runs without overriding isolation' }
                if ($mode -eq 'wrong-session') { Check ($batch.conversations[0].turns.Count -eq 2) 'Bad resume aborts remaining turns' }
                if ($mode -in @('missing-counter','reset-counter','execution')) { Check ($batch.conditionSummary[0].inputTokens -eq 200 -and $batch.conditionSummary[0].missingUsage -eq 2) 'Interrupted conversations keep first-turn usage and count missing follow-ups without estimation' }
                if ($mode -eq 'deadline') { Check (@($batch.conversations | Where-Object { $_.turns.Count -ge 3 }).Count -eq 0) 'Conversation deadline bounds otherwise successful turns' }
                if ($mode -in @('schema','malformed')) { Check ($batch.conversations[0].turns[0].answerDiagnostics[-1].reason -eq 'invalidAnswerShape') 'Unexpected answer shape has an explicit diagnostic' }
                if ($mode -eq 'mutation') { Check ($batch.conversations.Count -eq 1 -and -not $batch.conversations[0].pairValidated) 'Changed input stops batch and invalidates unpaired conversation' }
            }
        }
        $installed=Join-Path $fixture 'installed'
        [void][IO.Directory]::CreateDirectory($installed)
        & (Join-Path $PSScriptRoot '../scripts/install-agent-skill.ps1') -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $installed
        foreach ($name in @('prepare-unity-workflow-benchmark.ps1','invoke-unity-workflow-benchmark.ps1','unity-workflow-benchmark.psm1','replay-unity-workflow-benchmark.ps1')) {
            Check (Test-Path -LiteralPath (Join-Path $installed ".agents/skills/unity-scene-context/scripts/$name")) "Installation includes $name"
        }
    }
    Check ((Get-BenchmarkHash (Join-Path $root '.git/config')) -ceq $gitConfigHash) 'Workflow checks never write repository Git configuration'
    Check ((Get-BenchmarkStateFingerprint @(& git config --global --list --show-origin)) -ceq $globalGitConfig) 'Workflow checks never write global Git configuration'
    Write-Host "Workflow benchmark checks passed ($assertions assertions)."
} finally {
    Remove-Item Env:USC_WORKFLOW_TEST_MODE -ErrorAction SilentlyContinue
    $resolved=[IO.Path]::GetFullPath($fixture)
    if (-not $resolved.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture escaped temp root' }
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
}
