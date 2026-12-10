#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RunDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-workflow-benchmark.psm1') -DisableNameChecking
$source=(Resolve-Path -LiteralPath $RunDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw 'Replay requires a new output directory.' }
if ($output.StartsWith($source.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Keep replay output outside the original run.'
}
$report=Get-Content -LiteralPath (Get-WorkflowBenchmarkPath $source 'report.json') -Raw | ConvertFrom-Json -AsHashtable
$pack=Get-Content -LiteralPath (Get-WorkflowBenchmarkPath $source 'private-scenarios.json') -Raw | ConvertFrom-Json -AsHashtable
if ($report.benchmarkReportVersion -notin @(6,7) -or $report.replaySource -or $report.status -ne 'completed' -or
    $pack.workflowProtocolVersion -ne 3 -or $pack.workflowAnswerContractVersion -ne 2) {
    throw 'Replay requires an original, completed workflow report in format 6 or 7 with its protocol 3 answer pack.'
}
$report.sourceReportVersion=$report.benchmarkReportVersion
$report.benchmarkReportVersion=7
$report.replaySource=$source
$report.gradingMs=0
$watch=[Diagnostics.Stopwatch]::StartNew()
foreach ($conversation in $report.conversations) {
    $scenario=@($pack.scenarios | Where-Object id -CEQ $conversation.scenarioId)
    if ($scenario.Count -ne 1 -or $conversation.condition -notin @('baseline','skill')) { throw 'Conversation does not match the private answer pack.' }
    $previous=$null
    foreach ($run in $conversation.turns) {
        if ($run.number -notin @(1,2,3)) { throw 'Invalid turn number in original report.' }
        $log=Get-WorkflowBenchmarkPath $source $run.transcript
        $answer=Get-WorkflowBenchmarkPath $source $run.answerPath
        $forbidden=$run.auditPaths
        if ($report.sourceReportVersion -eq 6) {
            $forbidden=@($source,'private-scenarios.json','report.json','report.md')
            $forbidden+=@($report.gitProbes.workspace | Where-Object {$_ -and $_ -ne $conversation.workspace})
            if ($conversation.condition -eq 'baseline') { $forbidden+=@('unity.exe','SKILL.md','AgentContext','unity-scene-context','invoke-unity-asset-context','invoke-unity-vcs-diff','invoke-unity-change-summary','unity-serialized-context') }
        }
        $originalViolations=@($run.telemetry.violations)
        $run.telemetry=Get-WorkflowBenchmarkTelemetry $log $forbidden $conversation.workspace $previous -ForbidUnityCli:($conversation.condition -eq 'baseline')
        # The original report may know blocked paths no longer available to an offline replay.
        $run.telemetry.violations=@($run.telemetry.violations+@($originalViolations | Where-Object {$_ -and $_ -cne 'Command mentions excluded path: AgentContext'}) | Select-Object -Unique)
        if ($run.status -notin @('timeout','executionFailure')) {
            $run.status=if ($run.executionStatus -ne 'completed') { $run.executionStatus }
                elseif ($run.telemetry.telemetryFailed) { 'executionFailure' }
                elseif ($run.telemetry.violations.Count) { 'invalid' } else { 'completed' }
        }
        Set-WorkflowBenchmarkTurnGrade $run $scenario[0].turns[$run.number-1] $answer
        $previous=$run.telemetry
    }
    if ($conversation.pairValidated -and $conversation.status -notin @('timeout','executionFailure')) {
        $conversation.status=Get-WorkflowBenchmarkConversationStatus $conversation.turns
    }
}
$report.gradingMs=$watch.ElapsedMilliseconds
[void][IO.Directory]::CreateDirectory($output)
Write-WorkflowBenchmarkReport $output $report
Write-Host "Replay report: $(Join-Path $output 'report.md')"
