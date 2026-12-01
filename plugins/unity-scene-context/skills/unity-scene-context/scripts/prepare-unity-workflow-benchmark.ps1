#requires -Version 7.6
#requires -PSEdition Core
<#
.SYNOPSIS
Validates independently authored scenario facts and writes a private pack for human review.
.DESCRIPTION
Does not call a model, use the evaluated parser, drive Unity, or change project files.
The definition supplies workflowProtocolVersion=3, workflowAnswerContractVersion=2, inputPaths, revisions and scenarios.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UnityProjectRoot,
    [Parameter(Mandatory)][string]$DefinitionPath,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-context-benchmark.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-workflow-benchmark.psm1') -DisableNameChecking
$root=ConvertTo-AgentFullPath (Resolve-Path -LiteralPath $UnityProjectRoot).Path
$output=ConvertTo-AgentFullPath $OutputDirectory
if ($output.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $output.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Keep private packs outside the project.' }
if (Test-Path -LiteralPath $output) { throw 'OutputDirectory already exists; earlier review packs are never overwritten.' }
$pack=Get-Content -LiteralPath $DefinitionPath -Raw | ConvertFrom-Json -AsHashtable
$pack.repositoryRoot=Get-WorkflowBenchmarkRepository $root
$pack.inputs=[ordered]@{}
foreach ($relative in @($pack.inputPaths | Sort-Object -Unique)) { $pack.inputs[$relative]=Get-BenchmarkHash (Get-WorkflowBenchmarkPath $root $relative) }
$pack.Remove('inputPaths')
$pack.preparedAtUtc=[DateTime]::UtcNow.ToString('o')
Assert-WorkflowBenchmarkPack $pack $root
$prefix=(& git -C $root rev-parse --show-prefix).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Cannot resolve project path in Git.' }
$git=(Get-Command git -CommandType Application | Select-Object -First 1).Source
$texts=@{}
foreach ($scenario in $pack.scenarios) {
    foreach ($turn in $scenario.turns) {
        foreach ($check in $turn.checks) {
            foreach ($evidence in $check.evidence) {
                $key="$($evidence.source)|$($evidence.revision)|$($evidence.path)"
                if (-not $texts.ContainsKey($key)) {
                    if ($evidence.source -eq 'worktree') { $texts[$key]=[IO.File]::ReadAllText((Get-WorkflowBenchmarkPath $root $evidence.path)) }
                    else {
                        $process=$null
                        try {
                            $process=New-BenchmarkProcess $git @('-C',$root,'show',"$($evidence.revision):$prefix$($evidence.path)") $root
                            $errorText=$process.StandardError.ReadToEndAsync()
                            $process.StandardInput.Close()
                            $texts[$key]=$process.StandardOutput.ReadToEnd()
                            $process.WaitForExit()
                            if ($process.ExitCode -ne 0) { throw "Cannot read historical evidence: $($errorText.GetAwaiter().GetResult())" }
                        } finally { Stop-BenchmarkProcess $process }
                    }
                }
                # Source bytes are hashed exactly; quotations accept platform newline differences only.
                if (-not $texts[$key].Replace("`r`n","`n").Contains(([string]$evidence.quote).Replace("`r`n","`n"),[StringComparison]::Ordinal)) { throw "Independent evidence missing for $($scenario.id)/$($check.id): $($evidence.path)" }
            }
        }
    }
}
# Recheck after reading all evidence so a moving input cannot produce a mixed review pack.
Assert-WorkflowBenchmarkPack $pack $root
[void][IO.Directory]::CreateDirectory($output)
$packPath=Join-Path $output 'scenarios.json'
Write-BenchmarkJson $packPath $pack
$hash=Get-BenchmarkHash $packPath
$lines=@('# Workflow pilot review','',"Pack SHA256: $hash",'',
    'Review the questions, complete expected collections, required checks, accepted alternatives, and evidence before launching a paid batch.',
    'Only structured facts are scored. Prose is retained but ungraded. A needsReview check cannot produce a successful conversation.',
    'Protocol 3 / workflow answer contract 2: exact-output compliance is scored. Required unresolved expectations block readiness.',
    'Inputs must remain unchanged. The launcher requires this reviewed pack hash; editing the pack requires a new review.','')
$evidenceIndex=@{};$evidenceEntries=@()
foreach ($scenario in $pack.scenarios) {
    $lines+=@("## $($scenario.id)",'',$scenario.brief,'')
    $number=0
    foreach ($turn in $scenario.turns) {
        $number++
        $lines+=@("### Turn $number",'',$turn.prompt,'','Public answer contract:',(@(Get-WorkflowBenchmarkContract $turn.responseSchema) -join "`n"),'','Response schema:','```json',($turn.responseSchema | ConvertTo-Json -Depth 90),'```','')
        foreach ($check in $turn.checks) {
            $lines+=@("#### $($check.id)",'',"Required: $($check.required). Comparison: $($check.comparison). Answer location: $($check.pointer).",'','Expected:','```json',(ConvertTo-Json -InputObject $check.expected -Depth 90),'```','')
            if ($check.Contains('absoluteTolerance')) { $lines+="Absolute tolerance: $($check.absoluteTolerance)." }
            if ($check.reviewReason) { $lines+="Needs review: $($check.reviewReason)" }
            foreach ($evidence in $check.evidence) {
                $key=ConvertTo-Json -InputObject $evidence -Depth 10 -Compress
                if (-not $evidenceIndex.ContainsKey($key)) { $evidenceIndex[$key]=$evidenceEntries.Count+1;$evidenceEntries+=$evidence }
                $label="E$($evidenceIndex[$key])"
                $lines+="[$label](#$($label.ToLowerInvariant())): $($evidence.path) [$($evidence.source) $($evidence.revision)]"
            }
            $lines+=''
        }
    }
}
$lines+=@('## Evidence appendix','')
for ($i=0;$i -lt $evidenceEntries.Count;$i++) {
    $evidence=$evidenceEntries[$i]
    $lines+=@("### E$($i+1)",'',"$($evidence.path) [$($evidence.source) $($evidence.revision)]",'','```text',$evidence.quote,'```','')
}
$unresolved=@($pack.scenarios | ForEach-Object { $_.turns } | ForEach-Object { $_.checks } | Where-Object { $_.required -and $_.reviewReason })
$lines+=@('## Readiness','',$(if ($unresolved.Count) { 'BLOCKED: unresolved required expectations. Resolve them and regenerate before review for a run.' } else { 'Evidence prepared; no unresolved required expectations. Offline parsing and sandbox Git checks must pass before marking a pilot ready for human review. Not a runtime certification.' }),"Repository root: $($pack.repositoryRoot)",'')
$lines+=@('## Inputs','', '```json',($pack.inputs | ConvertTo-Json -Depth 10),'```','',
    'After reviewing, supply scenarios.json and its reviewed hash, the dedicated authenticated Codex home, and the pinned Unity CLI path to the workflow launcher. Defaults are gpt-6-luna/high, 2 repetitions, 300 seconds per turn, and 600 seconds per conversation. No model was called during preparation.')
[IO.File]::WriteAllLines((Join-Path $output 'review.md'),$lines,[Text.UTF8Encoding]::new($false))
$overview=@('# Workflow pilot overview','',"Pack SHA256: $hash",'',
    $(if ($unresolved.Count) { 'BLOCKED: unresolved required expectations; resolve and regenerate before approving a run.' } else { 'Evidence prepared; see review.md and the pilot readiness checks before approving a run.' }), '',
    "$($pack.scenarios.Count) workflows, three fixed turns each. Defaults: two conditions and two repetitions; $($pack.scenarios.Count*12) model turns.",'',
    'Review these questions first, then [review.md](review.md) for full schemas, expected facts and independent evidence. Complex facts below show their size, not a substitute for their full expected values.',
    'This scores structured facts only; prose usefulness is unscored. Preparation did not call a model.','')
foreach ($scenario in $pack.scenarios) {
    $overview+=@("## $($scenario.id)",'',$scenario.brief,'')
    $number=0
    foreach ($turn in $scenario.turns) {
        $number++;$overview+=@("### Turn $number",'',$turn.prompt,'')
        foreach ($check in $turn.checks) {
            $expected=ConvertTo-Json -InputObject $check.expected -Depth 90 -Compress
            if ($expected.Length -gt 180) { $expected=if ($check.expected -is [array]) { "$($check.expected.Count) entries; see full review" } else { 'Structured value; see full review' } }
            $overview+="- $($check.id): $expected ($($check.comparison); required=$($check.required))."
        }
        $overview+=''
    }
}
[IO.File]::WriteAllLines((Join-Path $output 'overview.md'),$overview,[Text.UTF8Encoding]::new($false))
Write-Host "Review: $(Join-Path $output 'review.md')"
Write-Host "ScenarioPath: $packPath"
Write-Host "ReviewedScenarioSha256 (use only after review): $hash"
