#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-context-benchmark.psm1') -DisableNameChecking

function Get-WorkflowBenchmarkPath($Root, [string]$RelativePath) {
    $prefix=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $path=[IO.Path]::GetFullPath($RelativePath,$prefix)
    if ([IO.Path]::IsPathRooted($RelativePath) -or -not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { throw "Path escapes project: $RelativePath" }
    $cursor=$path
    while ($cursor.Length -ge $prefix.Length) {
        if ((Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked project input: $RelativePath" }
        $cursor=Split-Path $cursor
    }
    return $path
}

function ConvertTo-WorkflowBenchmarkCanonical($Value) {
    if ($Value -is [Collections.IDictionary]) {
        $sorted=[ordered]@{}
        foreach ($key in @($Value.Keys | Sort-Object -CaseSensitive)) { $sorted[$key]=ConvertTo-WorkflowBenchmarkCanonical $Value[$key] }
        return ,$sorted
    }
    if ($Value -is [array]) { return ,@($Value | ForEach-Object { ConvertTo-WorkflowBenchmarkCanonical $_ }) }
    if ($Value -is [ValueType] -and $Value -isnot [bool]) {
        # JSON numbers compare by value; exact serialized spellings remain strings.
        try { return [decimal]::Parse(([decimal]$Value).ToString('G29',[Globalization.CultureInfo]::InvariantCulture),[Globalization.CultureInfo]::InvariantCulture) } catch { }
    }
    return $Value
}

function Test-WorkflowBenchmarkEqual($Left, $Right) {
    return (ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $Left) -Depth 90 -Compress) -ceq (ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $Right) -Depth 90 -Compress)
}

function Get-WorkflowBenchmarkPointer($Answer, [string]$Pointer) {
    $value=$Answer
    foreach ($part in $Pointer.Substring(1).Split('/')) {
        $key=$part.Replace('~1','/').Replace('~0','~')
        if ($value -is [Collections.IDictionary] -and $value.Contains($key)) { $value=$value[$key] }
        elseif ($value -is [array] -and $key -match '^(0|[1-9][0-9]*)$' -and [long]$key -lt $value.Count) { $value=$value[[int]$key] }
        else { return @{present=$false;value=$null} }
    }
    return @{present=$true;value=$value}
}

function Get-WorkflowBenchmarkEvaluation($Turn, $Answer) {
    $diagnostics=@();$checks=@()
    foreach ($check in $Turn.checks) {
        $actual=Get-WorkflowBenchmarkPointer $Answer $check.pointer
        $reason=$null
        if ($check.reviewReason) { $reason='needsReview' }
        elseif (-not $actual.present) { $reason='absentField' }
        else {
            $match=switch ($check.comparison) {
                'exact' { Test-WorkflowBenchmarkEqual $actual.value $check.expected }
                'oneOf' { @($check.expected | Where-Object { Test-WorkflowBenchmarkEqual $actual.value $_ }).Count -gt 0 }
                'unordered' {
                    if ($actual.value -isnot [array] -or $check.expected -isnot [array]) { $false }
                    else {
                        $a=@($actual.value | ForEach-Object { ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $_) -Depth 90 -Compress } | Sort-Object -CaseSensitive)
                        $b=@($check.expected | ForEach-Object { ConvertTo-Json -InputObject (ConvertTo-WorkflowBenchmarkCanonical $_) -Depth 90 -Compress } | Sort-Object -CaseSensitive)
                        Test-WorkflowBenchmarkEqual $a $b
                    }
                }
                'numeric' {
                    $number=$actual.value -is [ValueType] -and $actual.value -isnot [bool]
                    $number -and [Math]::Abs([double]$actual.value-[double]$check.expected) -le $check.absoluteTolerance
                }
                default { throw "Unknown comparison: $($check.comparison)" }
            }
            if (-not $match) { $reason='mismatchedValue' }
        }
        $checks+=@{id=$check.id;required=$check.required;passed=($null -eq $reason)}
        if ($reason) { $diagnostics+=@{checkId=$check.id;pointer=$check.pointer;reason=$reason;required=$check.required;expected=$check.expected;actual=$actual.value;reviewReason=$check.reviewReason} }
    }
    $required=@($diagnostics | Where-Object required)
    $status=if (@($required | Where-Object reason -eq 'mismatchedValue').Count) { 'incorrect' }
        elseif (@($required | Where-Object reason -eq 'absentField').Count) { 'incomplete' }
        elseif ($required.Count) { 'needsReview' } else { 'correct' }
    return @{status=$status;checks=$checks;diagnostics=$diagnostics}
}

function Assert-WorkflowBenchmarkPack($Pack, $Root) {
    if ($Pack.workflowProtocolVersion -ne 1 -or -not $Pack.scenarios.Count -or -not $Pack.inputs.Count) { throw 'Unsupported or empty workflow pack.' }
    foreach ($path in $Pack.inputs.Keys) {
        $full=Get-WorkflowBenchmarkPath $Root $path
        if ((Get-BenchmarkHash $full) -cne $Pack.inputs[$path]) { throw "Reviewed input changed: $path" }
    }
    foreach ($revision in $Pack.revisions) {
        $resolved=& git -C $Root rev-parse --verify "$revision^{commit}" 2>$null
        if ($LASTEXITCODE -ne 0 -or ($resolved -join '').Trim() -cne $revision) { throw "Unavailable pinned revision: $revision" }
    }
    $ids=@{}
    foreach ($scenario in $Pack.scenarios) {
        if ($scenario.id -notmatch '^[a-zA-Z0-9_-]+$' -or $ids.ContainsKey($scenario.id) -or $scenario.turns.Count -ne 3) { throw 'Each scenario needs a unique safe ID and exactly three turns.' }
        $ids[$scenario.id]=$true
        foreach ($path in $scenario.assetPaths) { $null=Get-WorkflowBenchmarkPath $Root $path }
        foreach ($turn in $scenario.turns) {
            if (-not $turn.prompt -or -not $turn.responseSchema -or -not @($turn.checks | Where-Object required).Count) { throw 'Each turn needs a prompt, response schema and required checks.' }
            if ($turn.responseSchema.type -ne 'object' -or -not $turn.responseSchema.properties.answer -or -not $turn.responseSchema.properties.facts) { throw 'Response schema must contain prose answer and structured facts.' }
            $checkIds=@{}
            foreach ($check in $turn.checks) {
                if (-not $check.id -or $checkIds.ContainsKey($check.id) -or $check.pointer -notmatch '^/facts(?:/|$)' -or $check.comparison -notin @('exact','oneOf','unordered','numeric') -or $check.required -isnot [bool]) { throw 'Invalid or duplicate fact check.' }
                $checkIds[$check.id]=$true
                if (-not $check.Contains('expected') -or -not @($check.evidence).Count) { throw 'Every check needs expected facts and independent evidence.' }
                if ($check.comparison -eq 'numeric' -and ($check.absoluteTolerance -isnot [ValueType] -or $check.absoluteTolerance -is [bool] -or $check.absoluteTolerance -lt 0)) { throw 'Numeric checks require an explicit nonnegative absolute tolerance.' }
                foreach ($evidence in $check.evidence) {
                    if (-not $evidence.quote) { throw 'Evidence needs a literal source quotation.' }
                    $full=Get-WorkflowBenchmarkPath $Root $evidence.path
                    if ($evidence.source -eq 'revision') {
                        if ($evidence.revision -notin $Pack.revisions) { throw 'Evidence revision must be pinned.' }
                    } elseif ($evidence.source -ne 'worktree' -or -not $Pack.inputs.Contains($evidence.path)) { throw 'Worktree evidence must be hashed.' }
                }
            }
        }
    }
}

function Get-WorkflowBenchmarkInstructions($Root, $Pack) {
    $gitRoot=(& git -C $Root rev-parse --show-toplevel).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot resolve repository instructions.' }
    $gitRoot=[IO.Path]::GetFullPath($gitRoot)
    $paths=@();$cursor=$Root
    while ($cursor) {
        $paths+=Join-Path $cursor 'AGENTS.md'
        if ($cursor.Equals($gitRoot,[StringComparison]::OrdinalIgnoreCase)) { break }
        $cursor=Split-Path $cursor
    }
    $assets=@($Pack.inputs.Keys)+@($Pack.scenarios | ForEach-Object { $_.assetPaths })
    foreach ($asset in @($assets | Sort-Object -Unique)) {
        $cursor=Split-Path (Get-WorkflowBenchmarkPath $Root $asset)
        while ($cursor -and -not $cursor.Equals($Root,[StringComparison]::OrdinalIgnoreCase)) { $paths+=Join-Path $cursor 'AGENTS.md';$cursor=Split-Path $cursor }
    }
    $hashes=[ordered]@{};$texts=@()
    foreach ($path in @($paths | Sort-Object -Unique)) {
        $hashes[$path]=$null
        if (Test-Path -LiteralPath $path -PathType Leaf) { $hashes[$path]=Get-BenchmarkHash $path;$texts+="Instructions from ${path}:`n$([IO.File]::ReadAllText($path))" }
    }
    return @{hashes=$hashes;text=($texts -join "`n`n")}
}

function Get-WorkflowBenchmarkSnapshot($Root, $Pack, $PackPath, $SkillRoot) {
    $payload=[ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $SkillRoot -Recurse -File | Sort-Object FullName) { $payload[[IO.Path]::GetRelativePath($SkillRoot,$file.FullName)]=Get-BenchmarkHash $file.FullName }
    $project=Get-BenchmarkProjectState $Root
    $index=@(& git -C $Root ls-files --stage)
    if ($LASTEXITCODE -ne 0) { throw 'Cannot fingerprint the Git index.' }
    return @{project=(Get-BenchmarkStateFingerprint $project);head=$project.head;dirty=$project.dirty;index=(Get-BenchmarkStateFingerprint $index);instructions=(Get-WorkflowBenchmarkInstructions $Root $Pack).hashes;payload=$payload;pack=(Get-BenchmarkHash $PackPath)}
}

function New-WorkflowBenchmarkPrompt($Root, $Scenario, $Turn, $Instructions, $Condition, $SkillPath, [int]$TurnNumber) {
    $conditionText=if ($Condition -eq 'skill') { "Use the unity-scene-context skill at '$SkillPath/SKILL.md'. Follow its saved-state workflows. No Editor or bridge queries are needed." }
        else { 'Unity Scene Context is unavailable. Do not read its SKILL.md, packaged helpers, exporter code under Assets/Editor/AgentContext, or generated context. Use ordinary tools.' }
    return @"
Read-only saved-state Unity workflow. Project: $Root
Scenario: $($Scenario.id). Turn: $TurnNumber of 3.
Use saved working-tree bytes unless the question explicitly selects pinned Git revisions. You may read project YAML and C#, run ordinary installed executables, and create analysis scripts only in your current scratch directory.
Do not modify, save, stage, install, prune, or delete project content. Do not use live/unsaved state, MCPs, web tools, other skills, subagents, or other Codex sessions. Do not read benchmark packs, answer keys, reports, sibling workspaces, or pre-existing generated context. Do not read Git commit messages for the selected change-summary scenario; derive the summary from changes.
Repository instructions:
$Instructions
Benchmark instruction precedence reminder: $(Get-BenchmarkInstructionPrecedence)
$conditionText
Return a JSON object with a normal prose 'answer' and structured 'facts' matching the supplied response schema. Report uncertainty honestly; do not guess identities or claim play-mode validation. Raw YAML quotations are not required.
$($Scenario.brief)
Question:
$($Turn.prompt)
"@
}

function Get-WorkflowBenchmarkSession($LogPath, $ExpectedSession) {
    $events=@([IO.File]::ReadLines($LogPath) | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
    $started=@($events | Where-Object type -eq 'thread.started')
    $completed=@($events | Where-Object type -eq 'turn.completed')
    $sessionGuid=[guid]::Empty
    if ($started.Count -ne 1 -or $completed.Count -ne 1 -or -not [guid]::TryParse([string]$started[0].thread_id,[ref]$sessionGuid)) { throw 'Expected exactly one UUID session identity and one completed turn per invocation.' }
    if ($ExpectedSession -and $started[0].thread_id -cne $ExpectedSession) { throw 'Resumed worker changed session identity.' }
    return $started[0].thread_id
}

function Get-WorkflowBenchmarkTotals($Turns) {
    return @{inputTokens=($Turns.telemetry.usage.input_tokens | Measure-Object -Sum).Sum;cachedInputTokens=($Turns.telemetry.usage.cached_input_tokens | Measure-Object -Sum).Sum;outputTokens=($Turns.telemetry.usage.output_tokens | Measure-Object -Sum).Sum;workerMs=($Turns.elapsedMs | Measure-Object -Sum).Sum;missingUsage=@($Turns | Where-Object { -not $_.telemetry.usage }).Count}
}

function Write-WorkflowBenchmarkReport($Directory, $Report) {
    $Report.pairs=@(foreach ($group in @($Report.conversations | Group-Object scenarioId,repetition)) {
        $a=@($group.Group | Where-Object condition -eq 'baseline');$b=@($group.Group | Where-Object condition -eq 'skill')
        if ($a.Count -eq 1 -and $b.Count -eq 1 -and $a[0].status -eq 'correct' -and $b[0].status -eq 'correct' -and $a[0].pairValidated -and $b[0].pairValidated) {
            $x=Get-WorkflowBenchmarkTotals $a[0].turns;$y=Get-WorkflowBenchmarkTotals $b[0].turns
            @{scenarioId=$a[0].scenarioId;repetition=$a[0].repetition;tokenSavingsPercent=(Get-BenchmarkSavings ($x.inputTokens+$x.outputTokens) ($y.inputTokens+$y.outputTokens));timeSavingsPercent=(Get-BenchmarkSavings $x.workerMs $y.workerMs)}
        }
    })
    $Report.tokenSavings=Get-BenchmarkDistribution @($Report.pairs | ForEach-Object tokenSavingsPercent)
    $Report.timeSavings=Get-BenchmarkDistribution @($Report.pairs | ForEach-Object timeSavingsPercent)
    $Report.conditionSummary=@(foreach ($condition in @('baseline','skill')) {
        $conversations=@($Report.conversations | Where-Object condition -eq $condition)
        $turns=@($conversations | ForEach-Object { $_.turns })
        $totals=Get-WorkflowBenchmarkTotals $turns
        $totals.condition=$condition;$totals.attempted=$conversations.Count;$totals.correct=@($conversations | Where-Object status -eq 'correct').Count
        $totals.firstTurn=Get-WorkflowBenchmarkTotals @($turns | Where-Object number -eq 1)
        $totals.followUps=Get-WorkflowBenchmarkTotals @($turns | Where-Object number -gt 1)
        $totals.correctTurns=@($turns | Where-Object status -eq 'correct').Count
        $totals.requiredChecks=@($turns.checks | Where-Object required).Count
        $totals.passedRequiredChecks=@($turns.checks | Where-Object { $_.required -and $_.passed }).Count
        $totals
    })
    $Report.workflowSummary=@(foreach ($group in @($Report.conversations | Group-Object scenarioId,condition)) {
        $sample=$group.Group[0]
        @{scenarioId=$sample.scenarioId;condition=$sample.condition;attempted=$group.Count;correct=@($group.Group | Where-Object status -eq 'correct').Count;turns=@(foreach ($number in 1..3) {
            $turns=@($group.Group | ForEach-Object { $_.turns } | Where-Object number -eq $number)
            @{number=$number;attempted=$turns.Count;correct=@($turns | Where-Object status -eq 'correct').Count}
        })}
    })
    Write-BenchmarkJson (Join-Path $Directory 'report.json') $Report
    $token=if ($Report.pairs.Count) { "$($Report.tokenSavings.median)%" } else { 'N/A — no correct validated pairs' }
    $time=if ($Report.pairs.Count) { "$($Report.timeSavings.median)%" } else { 'N/A — no correct validated pairs' }
    $lines=@('# Unity workflow benchmark','',"Status: $($Report.status). Correct validated pairs: $($Report.pairs.Count).",'',
        'Verified factual/checklist accuracy. Prose usefulness and unsupported narrative claims are unscored.',
        'Pilot of selected workflows; shared machine/prompt caches. Audited isolation is not an OS read boundary.',
        'Tokens = input + output; cached input is already included. All totals include unsuccessful attempts; missing usage is not estimated.',
        "Median paired token savings: $token. Median paired worker-time savings: $time.",'',
        "Preparation: $($Report.preparationMs) ms. Grading: $($Report.gradingMs) ms. Input checks and orchestration are outside worker timing.",'',
        '| Condition | Conversations | Correct | Correct turns | Required checks passed | Total tokens | Cached input | Worker ms | Missing usage |',
        '|---|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.attempted) | $($s.correct) | $($s.correctTurns) | $($s.passedRequiredChecks)/$($s.requiredChecks) | $($s.inputTokens+$s.outputTokens) | $($s.cachedInputTokens) | $($s.workerMs) | $($s.missingUsage) |" }
    $lines+=@('', '| Condition | First-turn tokens | Follow-up tokens | First-turn ms | Follow-up ms |', '|---|---:|---:|---:|---:|')
    foreach ($s in $Report.conditionSummary) { $lines+="| $($s.condition) | $($s.firstTurn.inputTokens+$s.firstTurn.outputTokens) | $($s.followUps.inputTokens+$s.followUps.outputTokens) | $($s.firstTurn.workerMs) | $($s.followUps.workerMs) |" }
    $lines+=@('', '## Accuracy by workflow', '', '| Workflow | Condition | Correct conversations | Turn 1 correct | Turn 2 correct | Turn 3 correct |', '|---|---|---:|---:|---:|---:|')
    foreach ($s in $Report.workflowSummary) { $lines+="| $($s.scenarioId) | $($s.condition) | $($s.correct)/$($s.attempted) | $($s.turns[0].correct)/$($s.turns[0].attempted) | $($s.turns[1].correct)/$($s.turns[1].attempted) | $($s.turns[2].correct)/$($s.turns[2].attempted) |" }
    $lines+=@('', '## Conversations and turns', '', '| Workflow | Repeat | Condition | Conversation | Turn | Status | Tokens | Cached input | Worker ms | Answer | Prompt | Transcript |', '|---|---:|---|---|---:|---|---:|---:|---:|---|---|---|')
    foreach ($c in $Report.conversations) {
        foreach ($t in $c.turns) {
            $tokens=if ($t.telemetry.usage) { $t.telemetry.usage.input_tokens+$t.telemetry.usage.output_tokens } else { 'missing' }
            $lines+="| $($c.scenarioId) | $($c.repetition) | $($c.condition) | $($c.status) | $($t.number) | $($t.status) | $tokens | $($t.telemetry.usage.cached_input_tokens) | $($t.elapsedMs) | [answer]($($t.answerPath)) | [prompt]($($t.promptPath)) | [transcript]($($t.transcript)) |"
        }
    }
    $lines+=@('', '## Failure details', '')
    foreach ($c in $Report.conversations | Where-Object status -ne 'correct') {
        $lines+=@('', "### $($c.scenarioId), repeat $($c.repetition), $($c.condition): $($c.status)", '')
        if ($c.error) { $lines+=$c.error }
        foreach ($t in $c.turns) {
            foreach ($d in $t.answerDiagnostics) { $lines+="- Turn $($t.number), $($d.checkId) ($($d.pointer)): $($d.reason)." }
            foreach ($v in $t.telemetry.violations) { $lines+="- Turn $($t.number), isolation: $v" }
            if ($t.status -in @('executionFailure','timeout','invalid')) { $lines+="- Turn $($t.number): $($t.status). $($t.error)" }
        }
    }
    if ($Report.error) { $lines+=@('', "Batch error: $($Report.error)") }
    [IO.File]::WriteAllLines((Join-Path $Directory 'report.md'),$lines,[Text.UTF8Encoding]::new($false))
}

Export-ModuleMember -Function *-WorkflowBenchmark*
