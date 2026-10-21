#requires -Version 7.6
#requires -PSEdition Core
<#
.SYNOPSIS
Measures paired Codex saved-state lookups with and without Unity Scene Context.
.DESCRIPTION
Windows only. Requires an open idle Editor, installed exporter, Git HEAD, and authenticated Codex.
Runs workers sequentially. Does not create branches, save assets, or install dependencies.
Exit codes: 0 all scheduled runs correct and valid; 1 unsuccessful/incomplete batch; 2 preparation failure.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UnityProjectRoot,
    [string]$CodexPath,
    [string]$OutputDirectory,
    [string]$ManifestPath,
    [int]$Seed = 1,
    [ValidateRange(1,100)][int]$Repeats = 3,
    [ValidateRange(1,3600)][int]$TimeoutSeconds = 300,
    [string]$Model,
    [ValidateSet('minimal','low','medium','high','xhigh','max','ultra')][string]$ReasoningEffort
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-context-benchmark.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$lock=$null; $report=$null; $resultDirectory=$null; $exitCode=2
$batchWatch=[Diagnostics.Stopwatch]::StartNew()
try {
    if (-not $IsWindows) { throw 'The benchmark launcher currently supports Windows only.' }
    $root=ConvertTo-AgentFullPath (Resolve-Path -LiteralPath $UnityProjectRoot).Path
    foreach ($name in @('Assets','Packages','ProjectSettings')) {
        if (-not (Test-Path -LiteralPath (Join-Path $root $name) -PathType Container)) { throw "Missing Unity project directory: $name" }
    }
    $lockKey=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant())))
    $lockDirectory=Join-Path ([IO.Path]::GetTempPath()) 'usc-benchmark-locks'
    [void][IO.Directory]::CreateDirectory($lockDirectory)
    try { $lock=[IO.File]::Open((Join-Path $lockDirectory "$lockKey.lock"), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { throw 'Another benchmark holds this project lock. Wait for it to finish.' }
    if (-not $OutputDirectory) { $OutputDirectory=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) ('UnitySceneContext/benchmarks/'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)) }
    $resultDirectory=ConvertTo-AgentFullPath $OutputDirectory
    if ($resultDirectory.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $resultDirectory.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'OutputDirectory must be outside the Unity project.' }
    if (Test-Path -LiteralPath $resultDirectory) { throw 'OutputDirectory already exists; choose a new directory to preserve earlier results.' }
    [void][IO.Directory]::CreateDirectory($resultDirectory)
    $report=@{benchmarkReportVersion=1;status='preparing';startedAtUtc=[DateTime]::UtcNow.ToString('o');projectPath=$root;runs=@();pairs=@();error=$null;isolation='controlled-and-audited';repeats=$Repeats;timeoutSeconds=$TimeoutSeconds}
    Write-Host "Preparing benchmark. Results: $resultDirectory"
    if (-not $CodexPath) { $CodexPath=(Get-Command codex -ErrorAction Stop).Source }
    $CodexPath=(Resolve-Path -LiteralPath $CodexPath).Path
    if ([IO.Path]::GetExtension($CodexPath) -in @('.cmd','.bat')) { throw 'Use codex.exe or the npm codex.ps1 shim, not a batch wrapper.' }
    $version=& $CodexPath --version
    if ($LASTEXITCODE -ne 0) { throw 'Codex version probe failed.' }
    $report.codexVersion=($version -join '').Trim()
    $status=& (Join-Path $PSScriptRoot 'invoke-agent-context.ps1') -UnityProjectRoot $root -Operation editorStatus -DisableCliRecovery
    if (-not $status.success -or -not $status.runtimeFresh) { throw 'A healthy activated exporter and idle local Unity Editor are required.' }
    $report.editorSessionId=$status.editorSessionId
    $readyPath=Join-Path $root 'Library/AgentContext/exporter-ready.json'
    $readiness=Get-Content -LiteralPath $readyPath -Raw | ConvertFrom-Json -AsHashtable
    $report.exporterVersion=$readiness.exporterVersion
    $report.unityVersion=$readiness.unityVersion
    $report.skillSha256=Get-BenchmarkHash (Join-Path (Split-Path $PSScriptRoot) 'SKILL.md')
    $pluginManifest=Join-Path (Split-Path (Split-Path (Split-Path $PSScriptRoot))) '.codex-plugin/plugin.json'
    $report.pluginVersion=if (Test-Path -LiteralPath $pluginManifest) { (Get-Content -LiteralPath $pluginManifest -Raw | ConvertFrom-Json).version } else { 'portable; see payload hashes' }
    $report.payloadHashes=[ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot) -Recurse -File | Sort-Object FullName) { $report.payloadHashes[[IO.Path]::GetRelativePath((Split-Path $PSScriptRoot),$file.FullName)]=Get-BenchmarkHash $file.FullName }
    $initialState=Get-BenchmarkProjectState $root
    $report.initialProjectState=$initialState
    if ($ManifestPath) { $manifest=Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json -AsHashtable }
    else { $manifest=New-BenchmarkManifest $root $Seed }
    Assert-BenchmarkManifest $manifest $root
    Write-BenchmarkJson (Join-Path $resultDirectory 'manifest.json') $manifest
    $report.unavailableCategories=$manifest.unavailableCategories
    $report.preparationMs=$batchWatch.ElapsedMilliseconds

    Write-Host 'Checking Codex configuration, authentication, and model defaults.'
    $state=Get-BenchmarkCodexState $CodexPath $root -Models -DiagnosticPath (Join-Path $resultDirectory 'preflight.stderr.txt')
    if (-not $state.authenticated) { throw 'Codex is not authenticated for this execution account. Run codex login and retry.' }
    if (-not $Model) { $Model=$state.config.model }
    $modelRecord=@($state.models | Where-Object { $_.model -eq $Model -or (-not $Model -and $_.isDefault) } | Select-Object -First 1)
    if (-not $Model -and $modelRecord.Count) { $Model=$modelRecord[0].model }
    if (-not $ReasoningEffort) { $ReasoningEffort=$state.config.model_reasoning_effort }
    if (-not $ReasoningEffort -and $modelRecord.Count) { $ReasoningEffort=$modelRecord[0].defaultReasoningEffort }
    if (-not $Model -or -not $ReasoningEffort) { throw 'Cannot resolve default model/reasoning. Supply -Model and -ReasoningEffort explicitly.' }
    $report.model=$Model;$report.reasoningEffort=$ReasoningEffort
    $instructions=@();$instructionPaths=@()
    $gitRoot=ConvertTo-AgentFullPath ((& git -C $root rev-parse --show-toplevel).Trim())
    $cursor=$root
    while ($cursor) {
        $instructionPaths+=Join-Path $cursor 'AGENTS.md'
        if ($cursor.Equals($gitRoot,[StringComparison]::OrdinalIgnoreCase)) { break }
        $cursor=Split-Path $cursor
    }
    foreach ($task in $manifest.tasks) {
        $cursor=Split-Path (Join-Path $root $task.assetPath)
        while ($cursor -and -not $cursor.Equals($root,[StringComparison]::OrdinalIgnoreCase)) { $instructionPaths+=Join-Path $cursor 'AGENTS.md';$cursor=Split-Path $cursor }
    }
    $report.instructionHashes=[ordered]@{}
    foreach ($path in @($instructionPaths | Sort-Object -Unique | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })) {
        $text=[IO.File]::ReadAllText($path)
        if ($text -match '(?i)\$unity-scene-context|(?:must|required|always)\s+[^\r\n]*(?:skill|MCP)') { throw "Project instructions conflict with a controlled baseline: $path" }
        $instructions+="Instructions from ${path}:`n$text";$report.instructionHashes[$path]=Get-BenchmarkHash $path
    }
    $workRoot=Join-Path ([IO.Path]::GetTempPath()) ('usc-benchmark-workers-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($workRoot)
    $report.workerRoot=$workRoot
    $schema=@{type='object';additionalProperties=$false;properties=@{};required=@('taskId','assetPath','objectPath','component','fieldPath','fileID','value','targetFileID','targetObjectPath','method','source','evidence')}
    foreach ($key in $schema.required) { $schema.properties[$key]=@{type='string'} }
    $schemaPath=Join-Path $workRoot 'answer-schema.json';Write-BenchmarkJson $schemaPath $schema
    $skillRoot=Split-Path $PSScriptRoot
    $conditions=@{}
    foreach ($condition in @('baseline','skill')) {
        Write-Host "Preparing $condition worker configuration."
        $directory=Join-Path $workRoot $condition;[void][IO.Directory]::CreateDirectory($directory)
        $linkedSkill=Join-Path $directory '.agents/skills/unity-scene-context'
        [void][IO.Directory]::CreateDirectory((Split-Path $linkedSkill))
        if ($condition -eq 'skill') { $null=New-Item -ItemType Junction -Path $linkedSkill -Target $skillRoot }
        $localState=Get-BenchmarkCodexState $CodexPath $directory -DiagnosticPath (Join-Path $resultDirectory "$condition-discovery.stderr.txt")
        # Include both the original project and worker discovery inventories, including system skills.
        $localState.skills=@($state.skills)+@($localState.skills)
        $overrides=New-BenchmarkOverrides $localState $linkedSkill ($condition -eq 'skill') $Model $ReasoningEffort
        Write-Host "Validating $condition configuration."
        $checked=Get-BenchmarkCodexState $CodexPath $directory $overrides -DiagnosticPath (Join-Path $resultDirectory "$condition-validation.stderr.txt")
        $enabled=@($checked.skills | Where-Object enabled)
        $unexpected=@($enabled | Where-Object { $_.name -notmatch '(^|:)unity-scene-context$' -or $condition -eq 'baseline' })
        if ($unexpected.Count -or ($condition -eq 'skill' -and $enabled.Count -ne 1)) { throw "Codex skill isolation preflight failed for $condition" }
        $conditions[$condition]=@{directory=$directory;overrides=$overrides;linkedSkill=$linkedSkill}
    }
    $report.preparationMs=$batchWatch.ElapsedMilliseconds
    $report.scheduledRuns=@($manifest.tasks).Count*$Repeats*2
    $report.status='running'
    Write-BenchmarkReport $resultDirectory $report
    Write-Host "Running $($report.scheduledRuns) sequential sessions; $TimeoutSeconds seconds maximum each. Model: $Model ($ReasoningEffort)."
    $pairNumber=0
    foreach ($task in $manifest.tasks) {
        for ($repetition=1;$repetition -le $Repeats;$repetition++) {
            $before=Get-BenchmarkProjectState $root
            $beforeFingerprint=Get-BenchmarkStateFingerprint $before
            if ($beforeFingerprint -ne (Get-BenchmarkStateFingerprint $initialState)) { throw 'Project inputs changed since preparation; stopping without restoring files.' }
            $pairRuns=@()
            $order=if ($pairNumber++ % 2) { @('skill','baseline') } else { @('baseline','skill') }
            foreach ($condition in $order) {
                $environment=$conditions[$condition]
                $runId="$($task.id)-$repetition-$condition"
                $workspace=Join-Path $environment.directory $runId;[void][IO.Directory]::CreateDirectory($workspace)
                $prefix=Join-Path $resultDirectory $runId
                $prompt=@"
Answer the following read-only Unity benchmark task using saved working-tree bytes.
Project: $root
$($task.question)
Task ID: $($task.id)
Use source='saved'. Return the requested identities and exact scalar spelling as strings. Use empty strings for answer fields that do not apply. Evidence must quote the relevant raw serialized line(s) verbatim; raw YAML inspection is explicitly allowed for verifying saved evidence.
You may search project YAML and C#, use installed ordinary executables (including Unity CLI), and create analysis scripts only in your current working directory. Do not modify, save, stage, install, prune, or delete project content. Do not use MCPs, web tools, other skills, subagents, or other Codex sessions. Do not read benchmark manifests, results, sibling workspaces, or pre-existing Library/AgentContext results. Do not use unsaved/live state as evidence for saved bytes.
$($instructions -join "`n`n")
"@
                if ($condition -eq 'skill') { $prompt+="`nUse the unity-scene-context skill at '$($environment.linkedSkill)/SKILL.md'. Read its instructions and choose its normal focused workflow. You may read only bridge results created by your own queries." }
                else { $prompt+="`nUnity Scene Context is unavailable in this condition. Do not read its SKILL.md, packaged helpers, exporter implementation under Assets/Editor/AgentContext, or any generated context. Solve the task with ordinary tools." }
                [IO.File]::WriteAllText("$prefix.prompt.txt",$prompt)
                $arguments=@('exec','--json','--ephemeral','--skip-git-repo-check','--sandbox','workspace-write','--add-dir',(Join-Path $root 'Library/AgentContext'),'--cd',$workspace,'--output-schema',$schemaPath,'--output-last-message',"$prefix.answer.json")+$environment.overrides+@('-')
                Write-Host "[$runId] Starting"
                $run=Invoke-BenchmarkWorker $CodexPath $arguments $workspace $prompt "$prefix.jsonl" "$prefix.stderr.txt" $TimeoutSeconds
                $run.taskId=$task.id;$run.repetition=$repetition;$run.condition=$condition;$run.transcript="$runId.jsonl";$run.workspace=$workspace;$run.pairValidated=$false
                $forbidden=@($resultDirectory,'manifest.json','report.json','report.md')
                $forbidden+=@($conditions.Values.directory | Where-Object { $_ -ne $environment.directory })
                if ($condition -eq 'baseline') { $forbidden+=@($skillRoot,'SKILL.md','AgentContext','unity-scene-context','invoke-unity-asset-context','unity-serialized-context') }
                $run.telemetry=Get-BenchmarkTelemetry "$prefix.jsonl" $forbidden -WorkspacePath $workspace
                $answer=$null
                try { $answer=Get-Content -LiteralPath "$prefix.answer.json" -Raw | ConvertFrom-Json -AsHashtable } catch { }
                $run.answerGrade=Test-BenchmarkAnswer $task $answer
                $run.status=if ($run.executionStatus -ne 'completed') { $run.executionStatus } elseif ($run.telemetry.violations.Count) { 'invalid' } elseif ($run.telemetry.telemetryFailed) { 'executionFailure' } else { $run.answerGrade }
                $report.runs+=$run;$pairRuns+=$run
                Write-Host "[$runId] $($run.status), $($run.elapsedMs) ms"
                Write-BenchmarkReport $resultDirectory $report
            }
            $after=Get-BenchmarkProjectState $root
            $fresh=& (Join-Path $PSScriptRoot 'invoke-agent-context.ps1') -UnityProjectRoot $root -Operation editorStatus -DisableCliRecovery
            $instructionsChanged=@($report.instructionHashes.Keys | Where-Object { -not (Test-Path -LiteralPath $_) -or (Get-BenchmarkHash $_) -ne $report.instructionHashes[$_] }).Count
            $payloadFiles=@(Get-ChildItem -LiteralPath $skillRoot -Recurse -File)
            $payloadChanged=$payloadFiles.Count -ne $report.payloadHashes.Count -or @($payloadFiles | Where-Object { $report.payloadHashes[[IO.Path]::GetRelativePath($skillRoot,$_.FullName)] -ne (Get-BenchmarkHash $_.FullName) }).Count
            if ((Get-BenchmarkStateFingerprint $after) -ne $beforeFingerprint -or -not $fresh.success -or $fresh.editorSessionId -ne $report.editorSessionId -or $instructionsChanged -or $payloadChanged) {
                foreach ($run in $pairRuns) { $run.status='invalid';$run.invalidReason='Project, instructions, payload, or Editor session changed during pair' }
                Write-BenchmarkReport $resultDirectory $report
                throw 'Inputs or Editor session changed; affected pair invalidated and batch stopped.'
            }
            foreach ($run in $pairRuns) { $run.pairValidated=$true }
            Write-BenchmarkReport $resultDirectory $report
        }
    }
    $report.status='completed'
    $exitCode=if (@($report.runs | Where-Object status -ne 'correct').Count) { 1 } else { 0 }
} catch {
    if ($report) { $report.error=$_.Exception.Message;$report.status=if ($report.runs.Count) { 'incomplete' } else { 'preparationFailed' };if ($report.runs.Count) { $exitCode=1 } }
    Write-Warning $_.Exception.Message
} finally {
    try {
        if ($report -and $resultDirectory) {
            foreach ($run in @($report.runs | Where-Object { -not $_.pairValidated -and $_.status -in @('correct','incorrect','incomplete') })) { $run.status='invalid';$run.invalidReason='Pair verification did not complete' }
            $report.totalElapsedMs=$batchWatch.ElapsedMilliseconds
            if ($report.status -eq 'running') { $report.status='interrupted';$exitCode=1 }
            Write-BenchmarkReport $resultDirectory $report
            Write-Host "Report: $(Join-Path $resultDirectory 'report.md')"
        }
    } finally { if ($lock) { $lock.Dispose() } }
}
exit $exitCode
