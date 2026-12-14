#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$EditorPath,
    [Parameter(Mandatory = $true)][string]$EditorVersion,
    [string]$PipelineCliPath
)
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $EditorPath -PathType Leaf)) { throw "Unity Editor executable not found: $EditorPath" }
if ($EditorVersion -notmatch '^\d+\.\d+\.\d+[abfp]\d+$') { throw 'Pass the installed Unity Editor version.' }
$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$originalPath = $env:PATH
$verified = $false
$process = $null
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('agent-context-editor-' + [Guid]::NewGuid().ToString('N'))
try {
    $destination = Join-Path $fixture 'Assets/Editor/AgentContext'
    New-Item -ItemType Directory -Force -Path $destination, (Join-Path $fixture 'Packages'), (Join-Path $fixture 'ProjectSettings') | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)
    $packages = '{"dependencies":{}}'
    if ($PipelineCliPath) {
        $PipelineCliPath = (Resolve-Path -LiteralPath $PipelineCliPath).Path
        $packages = '{"dependencies":{"com.unity.pipeline":"1.1.0"}}'
    }
    [IO.File]::WriteAllText((Join-Path $fixture 'Packages/manifest.json'), $packages, $utf8)
    [IO.File]::WriteAllText((Join-Path $fixture 'ProjectSettings/ProjectVersion.txt'), ("m_EditorVersion: {0}" -f $EditorVersion), $utf8)
    $source = Join-Path $repositoryRoot 'plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext'
    foreach ($file in Get-ChildItem -LiteralPath $source -Filter '*.cs' -File) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $destination $file.Name)
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'unity-scene-context/BridgeRecoveryCheck.cs') -Destination (Join-Path $fixture 'Assets/Editor/BridgeRecoveryCheck.cs')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'unity-scene-context/BridgeFieldFixture.cs') -Destination (Join-Path $fixture 'Assets/BridgeFieldFixture.cs')
    $helpers = Join-Path $repositoryRoot 'plugins/unity-scene-context/skills/unity-scene-context/scripts'
    $manifest = Join-Path $fixture 'Packages/manifest.json'
    $manifestBefore = [IO.File]::ReadAllText($manifest)
    # Restrict discovery for this process and its children; do not change user PATH.
    $env:PATH = if ($IsWindows) { Join-Path $env:SystemRoot 'System32' } else { $PSHOME }
    Push-Location $fixture
    try {
        if (Get-Command unity,unity.exe -CommandType Application -ErrorAction SilentlyContinue) { throw 'Editor fixture unexpectedly discovers Unity CLI' }
    } finally { Pop-Location }
    $log = Join-Path $fixture 'editor-check.log'
    $start = [Diagnostics.ProcessStartInfo]::new($EditorPath)
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $repositoryRoot
    $start.CreateNoWindow = $true
    $start.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    foreach ($argument in @('-batchmode', '-nographics', '-projectPath', $fixture, '-executeMethod', 'BridgeRecoveryCheck.Run', '-logFile', $log)) { $start.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($start)
    $context = Join-Path $fixture 'Library/AgentContext'
    $ready = Join-Path $context 'client-check-ready.txt'
    $deadline = [DateTime]::UtcNow.AddSeconds(180)
    while (-not (Test-Path -LiteralPath $ready)) {
        if ($process.HasExited) { throw "Unity fixture exited before client checks. Log: $log" }
        if ([DateTime]::UtcNow -ge $deadline) { throw "Unity fixture readiness timed out. Log: $log" }
        Start-Sleep -Milliseconds 250
    }
    $single = & (Join-Path $helpers 'invoke-agent-context.ps1') -UnityProjectRoot $fixture -Operation findObjects -QueryJson '{"objectName":"DependencyFreeFixture"}' -DisableCliRecovery -TimeoutSeconds 20
    if (-not $single.success -or -not $single.runtimeFresh -or $single.counts.returned -ne 1) { throw 'Package-free one-shot discovery failed' }
    $identity = Get-Content -Raw -LiteralPath $single.outputPaths[0] | ConvertFrom-Json
    if ($identity.name -ne 'DependencyFreeFixture' -or -not $identity.indexedPath) { throw 'Discovery did not return the live fixture identity' }
    $queries = @(@{operation='objectDetails'; query=@{indexedPath=$identity.indexedPath;include=@('transform','components')}}, @{operation='findObjects';query=@{objectName='DependencyFreeFixture'}}) | ConvertTo-Json -Depth 10
    $session = & (Join-Path $helpers 'invoke-agent-context-session.ps1') -UnityProjectRoot $fixture -QueriesJson $queries -FinalStatusCheck -DisableCliRecovery -TimeoutSeconds 20
    if (-not $session.success -or -not $session.runtimeFresh -or $session.queries.Count -ne 2 -or @($session.queries | Where-Object { -not $_.runtimeFresh }).Count) { $session | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath (Join-Path $context 'failed-client-session.json'); throw ('Package-free session failed: ' + ($session.errors | ConvertTo-Json -Compress)) }
    $details = Get-Content -Raw -LiteralPath $session.queries[0].outputPaths[0]
    $detailRecord = $details | ConvertFrom-Json
    $transform = @($detailRecord.components | Where-Object componentType -eq 'UnityEngine.Transform')[0]
    $position = @($transform.projection.values | Where-Object name -eq 'localPosition')[0].value
    if ($position -ne '(1.00, 2.00, 3.00)') { throw ('Unsaved transform was not preserved: ' + $details) }
    $readiness = Get-Content -Raw -LiteralPath (Join-Path $context 'exporter-ready.json') | ConvertFrom-Json
    if ($readiness.editorProcessId -ne $process.Id -or $readiness.editorSessionId -ne $session.editorSessionId) { throw 'An import worker replaced main Editor readiness' }
    if ($details -notmatch 'UnityEngine.BoxCollider' -or $details -notmatch 'DependencyFreeFixture') { throw 'Session did not inspect the live fixture component' }
    foreach ($selection in @(@{path='count'; expected=@('count')}, @{path='offset'; expected=@('offset', 'offset.x', 'offset.y', 'offset.z')})) {
        $fieldPath = $selection.path
        $query = @{indexedPath=$identity.indexedPath; componentTypes=@('BridgeFieldFixture'); include=@('serializedFields'); fieldPaths=@($fieldPath)} | ConvertTo-Json -Compress
        $filtered = & (Join-Path $helpers 'invoke-agent-context.ps1') -UnityProjectRoot $fixture -Operation objectDetails -QueryJson $query -DisableCliRecovery -TimeoutSeconds 20
        if (-not $filtered.success -or -not $filtered.runtimeFresh) { throw 'Focused live serialized query failed' }
        $record = Get-Content -Raw -LiteralPath $filtered.outputPaths[0] | ConvertFrom-Json
        $fields = @($record.components | Where-Object componentType -eq 'BridgeFieldFixture' | ForEach-Object { $_.serializedFields })
        if (-not $fields.Count -or @(Compare-Object -ReferenceObject $selection.expected -DifferenceObject @($fields.path) -CaseSensitive).Count) {
            throw "fieldPaths must return $fieldPath and all of its descendants, without unrelated fields"
        }
    }
    $batchQueries = @(
        @{operation='objectDetails';query=@{objectName='DependencyFreeFixture';include=@('transform')}},
        @{operation='objectDetails';query=@{objectName='Absent';include=@('transform')}},
        @{operation='objectDetails';query=@{objectName='DependencyFreeFixture';include=@('components')}}
    )
    $sessionArgs = @{UnityProjectRoot=$fixture; BatchInspectorQueries=$true; DisableCliRecovery=$true}
    $batch = & (Join-Path $helpers 'invoke-agent-context-session.ps1') @sessionArgs -QueriesJson ($batchQueries | ConvertTo-Json -Depth 10)
    if (!$batch.success -or $batch.queries.Count -ne 2 -or $batch.queries[0].operation -ne 'batchObjectDetails') {
        throw "Expected one grouped Inspector batch and one independent projection. $($batch.errors | ConvertTo-Json -Compress)"
    }
    $records = (Get-Content -Raw -LiteralPath $batch.queries[0].outputPaths[0] | ConvertFrom-Json).objects
    if ($records.Count -ne 2 -or $records[0].details.name -ne 'DependencyFreeFixture' -or !$records[1].errorCode) { throw 'Batch lost order or per-target errors' }
    $reversed = & (Join-Path $helpers 'invoke-agent-context-session.ps1') @sessionArgs -QueriesJson ($batchQueries[1,0] | ConvertTo-Json -Depth 10) -KeepArtifacts
    $reverseRecords = (Get-Content -Raw -LiteralPath $reversed.queries[0].outputPaths[0] | ConvertFrom-Json).objects
    if (!$reverseRecords[0].errorCode -or $reverseRecords[1].details.name -ne 'DependencyFreeFixture') { throw 'Reordered batch reused the wrong records' }

    # At the half-second polling interval, this crosses a one-second token lifetime.
    $burst = @(@{operation='findObjects';query=@{objectName='DependencyFreeFixture'}}) * 7
    $before = @(Get-ChildItem "$context/Results/*.editor-status.json").Count
    $burstResult = & (Join-Path $helpers 'invoke-agent-context-session.ps1') @sessionArgs -QueriesJson ($burst | ConvertTo-Json -Depth 10) -StatusFreshnessSeconds 1
    $negotiations = @(Get-ChildItem "$context/Results/*.editor-status.json").Count - $before
    if (!$burstResult.success -or $burstResult.queries.Count -ne 7 -or $negotiations -lt 2 -or $negotiations -ge 7) {
        throw "Expected token reuse and renewal across seven inspections. Negotiations $negotiations. $($burstResult.errors | ConvertTo-Json -Compress)"
    }

    $client = Join-Path $helpers 'invoke-agent-context.ps1'
    $probe = @{UnityProjectRoot=$fixture; Operation='findObjects'; QueryJson='{"objectName":"DependencyFreeFixture"}'; DisableCliRecovery=$true}
    $original = & $client @probe -KeepArtifacts
    $hit = & $client @probe -StatusToken $original.statusToken
    if ($original.provenance -ne 'live' -or $hit.provenance -ne 'cached' -or $original.outputPaths[0] -ne $hit.outputPaths[0]) { throw 'Expected same-session reuse' }
    if ((Get-Content -LiteralPath $original.responsePath -Raw | ConvertFrom-Json).transient) { throw 'Retained history must survive idle cleanup' }
    $history = Join-Path $context 'artifact-manifest.json'
    if (Test-Path -LiteralPath $history) { throw 'Live requests unexpectedly created a manifest' }
    foreach ($size in 0,10000) {
        $entries = for ($i = 0; $i -lt $size; $i++) {
            $id = "prior-$i"
            $path = Join-Path $context "Responses/$id.response.json"
            $record = '{"schemaVersion":"3.0","request":{"requestId":"' + $id + '","operation":"editorStatus"},"success":true,"outputPaths":[]}'
            [IO.File]::WriteAllText($path, $record)
            [IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.AddDays(-1))
            '{"requestId":"' + $id + '","status":"completed"}'
        }
        [IO.File]::WriteAllText($history, '{"entries":[' + ($entries -join ',') + ']}')
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $guard = [IO.File]::Open($history,'Open','ReadWrite','None')
        try {
            $artifactLock = [IO.File]::Open((Join-Path $context '.artifact.lock'),'OpenOrCreate','ReadWrite','None')
            try { $status = & $client -UnityProjectRoot $fixture -Operation editorStatus -VerifyBundledExporter -DisableCliRecovery -TimeoutSeconds 15 }
            finally { $artifactLock.Dispose() }
            $elapsed = $timer.ElapsedMilliseconds
            $live = & $client @probe -StatusToken $status.statusToken
            if (!$status.runtimeFresh -or !$live.success -or $live.provenance -ne 'cached' -or $elapsed -ge 15000) { throw "History blocked live queries at $size entries" }
            Write-Output "History $size entries, status ${elapsed}ms, inspection $($timer.ElapsedMilliseconds - $elapsed)ms"
            $timer.Restart()
            $cold = & $client @probe -KeepArtifacts -StatusToken $status.statusToken
            if (!$cold.success -or $cold.provenance -ne 'live' -or $timer.ElapsedMilliseconds -ge 15000) { throw 'Fresh inspection blocked by history' }
            Write-Output "Fresh inspection $($timer.ElapsedMilliseconds)ms"
            if ($PipelineCliPath) {
                Import-Module (Join-Path $helpers 'unity-cli-support.psm1') -DisableNameChecking
                foreach ($attempt in 1..3) {
                    $status = & $client -UnityProjectRoot $fixture -Operation editorStatus -VerifyBundledExporter -DisableCliRecovery -TimeoutSeconds 15
                    $check = Invoke-SceneCliDiagnostics -Root $fixture -UnityCliPath $PipelineCliPath -TimeoutSeconds 15 -ExpectedEditorProcessId $process.Id -ReadinessOnly -WaitUntilReady
                    if (!$status.runtimeFresh -or !$check.pipelineVisible -or !$check.ready -or $check.editor.pid -ne $process.Id -or $check.durationMs -ge 15000) {
                        throw "Pipeline verification failed for fixture $fixture. $($check | ConvertTo-Json -Depth 5)"
                    }
                    Write-Output "Pipeline PID $($process.Id), attempt $attempt, $($check.durationMs)ms"
                }
            }
        } finally { $guard.Dispose() }
    }
    $diagnostics = & (Join-Path $helpers 'get-agent-context-diagnostics.ps1') -UnityProjectRoot $fixture -Probe -TimeoutSeconds 10 | ConvertFrom-Json
    if (-not $diagnostics.statusProbe.responded -or $null -ne $diagnostics.cli) { throw 'Healthy local diagnostics unexpectedly require CLI' }
    if ([IO.File]::ReadAllText($manifest) -cne $manifestBefore) { throw 'Package manifest changed during client queries' }
    if (Get-ChildItem -LiteralPath (Join-Path $fixture 'Assets') -Filter '*.unity' -Recurse) { throw 'Client queries saved an authored scene' }
    $workerChecks = Join-Path $fixture 'Library/WorkerBridgeChecks'
    $workerDeadline = [DateTime]::UtcNow.AddSeconds(30)
    while (-not @(Get-ChildItem -LiteralPath $workerChecks -Filter '*.passed' -ErrorAction SilentlyContinue).Count) {
        if ($process.HasExited -or [DateTime]::UtcNow -ge $workerDeadline) { throw 'Real asset import workers did not verify bridge exclusion' }
        Start-Sleep -Milliseconds 250
    }
    [IO.File]::WriteAllText((Join-Path $context 'client-check-complete.txt'), 'passed')
    if (-not $process.WaitForExit(30000)) {
        $process.Kill()
        $process.WaitForExit()
        throw "Unity fixture check timed out. Log: $log"
    }
    $result = Join-Path $fixture 'Library/AgentContext/bridge-check-result.txt'
    if ($process.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $result)) {
        throw "Unity fixture check failed (exit $($process.ExitCode)). Log: $log"
    }
    $offlineBatch = & (Join-Path $helpers 'invoke-agent-context-session.ps1') @sessionArgs -QueriesJson ($batchQueries[1,0] | ConvertTo-Json -Depth 10) -AllowCached
    if (!$offlineBatch.success -or $offlineBatch.runtimeFresh -or $offlineBatch.queries[0].outputPaths[0] -ne $reversed.queries[0].outputPaths[0]) {
        throw 'Offline batch lookup must match target order despite additional Unity serialization fields'
    }
    $offline = & $client @probe -AllowCached -TimeoutSeconds 3
    if ($offline.provenance -ne 'staleCached' -or $offline.runtimeFresh -or $offline.outputPaths[0] -ne $cold.outputPaths[0]) {
        throw 'Offline inspection must label the latest preserved result as stale'
    }
    $verified = $true
    Get-Content -LiteralPath $result
}
finally {
    $env:PATH = $originalPath
    if ($process -and -not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
    # Keep failed fixtures and their logs available for diagnosis.
    if ($verified -and $process -and $process.HasExited -and $process.ExitCode -eq 0 -and (Test-Path -LiteralPath $result)) {
        $resolved = [IO.Path]::GetFullPath($fixture)
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + [IO.Path]::DirectorySeparatorChar
        if ($resolved.StartsWith($tempRoot, (Get-AgentPathComparison)) -and (Split-Path $resolved -Leaf) -like 'agent-context-editor-*') {
            try { Remove-Item -LiteralPath $resolved -Recurse -Force }
            catch { Write-Warning "Unity verification passed; a background Unity service still holds the temporary fixture: $resolved. $($_.Exception.Message)" }
        }
    }
}
