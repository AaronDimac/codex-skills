#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()

Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$client = Join-Path $repositoryRoot 'plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-agent-context.ps1'
$sessionClient = Join-Path $repositoryRoot 'plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-agent-context-session.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('unity-scene-context-client-' + [Guid]::NewGuid().ToString('N'))
$projectRoot = Join-Path $testRoot 'nested\SampleProject'
$script:assertions = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    $script:assertions++
    if ($Expected -ne $Actual) { throw "Assertion failed: $Message`nExpected: $Expected`nActual:   $Actual" }
}

function Start-FakeExporter {
    param([string]$Root, [int]$RequestCount, [string]$TargetProvenance = 'live', [int]$StatusProcessId = $PID, [switch]$FirstStatusBusy, [switch]$FirstStatusPlaying, [switch]$DropQuery)
    return Start-Job -ArgumentList $Root, $RequestCount, $TargetProvenance, $StatusProcessId, ([bool]$FirstStatusBusy), ([bool]$FirstStatusPlaying), ([bool]$DropQuery) -ScriptBlock {
        param($project, $count, $targetProvenance, $statusProcessId, $firstStatusBusy, $firstStatusPlaying, $dropQuery)
        $handled = @{}
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while ($handled.Count -lt $count -and [DateTime]::UtcNow -lt $deadline) {
            foreach ($path in @(Get-ChildItem -LiteralPath (Join-Path $project 'Library/AgentContext/Requests') -Filter '*.request.json' -File -ErrorAction SilentlyContinue)) {
                if ($handled.ContainsKey($path.FullName)) { continue }
                try { $request = Get-Content -Raw -LiteralPath $path.FullName | ConvertFrom-Json } catch { continue }
                $outputPaths = @()
                if ($request.operation -eq 'editorStatus') {
                    $output = Join-Path $project "Library/AgentContext/Results/$($request.requestId).editor-status.json"
                    $captured = [DateTime]::UtcNow.ToString('o')
                    $tokenPayload = [ordered]@{ schemaVersion = '3.0'; sessionId = 'live-session'; editorProcessId = $statusProcessId; capturedAtUtc = $captured; operations = @('editorStatus','descendantComponents') } | ConvertTo-Json -Compress
                    $statusToken = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($tokenPayload))
                    [ordered]@{ schemaVersion = '3.0'; exporterVersion = 'fixture'; projectPath = [IO.Path]::GetFullPath($project); capturedAtUtc = $captured; editorSessionId = 'live-session'; editorProcessId = $statusProcessId; isCompiling = ($firstStatusBusy -and $handled.Count -eq 0); isUpdating = $false; isPlaying = ($firstStatusPlaying -and $handled.Count -eq 0); statusToken = $statusToken; capabilities = [ordered]@{ supportedRequestSchemas = @('3.0'); operations = @('editorStatus','descendantComponents') } } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $output -Encoding UTF8
                    $outputPaths = @($output)
                }
                if($dropQuery -and $request.operation -ne 'editorStatus'){$handled[$path.FullName]=$true;continue}
                $provenance = if ($request.operation -eq 'editorStatus') { 'live' } else { $targetProvenance }
                $now = [DateTime]::UtcNow.ToString('o')
                [ordered]@{ schemaVersion = '3.0'; exporterVersion = 'fixture'; request = $request; requestedAtUtc = $now; startedAtUtc = $now; completedAtUtc = $now; requestFingerprint = 'fixture-live'; editorSessionId = 'live-session'; editorProcessId = $statusProcessId; projectPath = [IO.Path]::GetFullPath($project); unityVersion = 'fixture'; activeScenePath = ''; provenance = $provenance; success = $true; outputPaths = $outputPaths; outputs = @(); counts = [ordered]@{ scanned=1; matched=1; returned=1; omitted=0; hasMore=$false }; warnings=@() } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $project "Library/AgentContext/Responses/$($request.requestId).response.json") -Encoding UTF8
                $handled[$path.FullName] = $true
            }
            Start-Sleep -Milliseconds 50
        }
    }
}

New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot 'Assets'), (Join-Path $projectRoot 'Packages'), (Join-Path $projectRoot 'ProjectSettings'), (Join-Path $projectRoot 'Library/AgentContext/Responses') | Out-Null
$manifestPath = Join-Path $projectRoot 'Packages/manifest.json'
Set-Content -LiteralPath $manifestPath -Value '{"dependencies":{}}' -Encoding UTF8
$manifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
try {
    $request = [ordered]@{
        schemaVersion = '3.0'
        requestId = 'cached-01'
        operation = 'descendantComponents'
        query = [ordered]@{ scenePath = 'Assets/Fixture.unity'; rootPath = 'Root'; componentTypes = @('UnityEngine.Collider') }
        limits = [ordered]@{ maxResults = 50 }
    }
    $response = [ordered]@{
        schemaVersion = '3.0'
        exporterVersion = '3.0.0'
        request = $request
        requestedAtUtc = [DateTime]::UtcNow.AddMinutes(-5).ToString('o')
        startedAtUtc = [DateTime]::UtcNow.AddMinutes(-5).ToString('o')
        completedAtUtc = [DateTime]::UtcNow.AddMinutes(-4).ToString('o')
        requestFingerprint = 'fixture'
        editorSessionId = 'offline-session'
        editorProcessId = 1
        projectPath = [System.IO.Path]::GetFullPath($projectRoot)
        unityVersion = 'fixture'
        activeScenePath = 'Assets/Fixture.unity'
        success = $true
        error = $null
        outputPaths = @()
        outputs = @()
        counts = [ordered]@{ scanned = 1; matched = 1; returned = 1; omitted = 0; hasMore = $false }
        warnings = @()
    }
    $responsePath = Join-Path $projectRoot 'Library/AgentContext/Responses/cached-01.response.json'
    $response | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $responsePath -Encoding UTF8

    $result = & $client -Operation descendantComponents -StartPath (Join-Path $testRoot 'nested') -AllowCached
    Assert-True ($result.freshness.kind -eq 'staleCached') 'AllowCached must label an offline fallback as staleCached'
    Assert-True (-not $result.freshness.runtimeFresh) 'Cached fallback must not claim runtime freshness'
    Assert-True ($result.editorSessionId -eq 'offline-session') 'Cached fallback must preserve session metadata'
    Assert-True ($result.projectPath -eq [System.IO.Path]::GetFullPath($projectRoot)) 'Nested root discovery must select the cached project'

    $sourceDirectory = Join-Path $projectRoot 'Assets/Editor/AgentContext'
    New-Item -ItemType Directory -Force -Path $sourceDirectory, (Join-Path $projectRoot 'Library/AgentContext/Requests'), (Join-Path $projectRoot 'Library/AgentContext/Results') | Out-Null
    foreach ($name in @('AgentSceneSnapshotExporter.cs','AgentSceneSnapshotExporter.Discovery.cs','AgentSceneSnapshotExporter.Artifacts.cs','AgentContextProjectionProvider.cs')) { Set-Content -LiteralPath (Join-Path $sourceDirectory $name) -Value '// fixture' }
    [ordered]@{ schemaVersion='3.0'; exporterVersion='future-compatible'; projectPath=[IO.Path]::GetFullPath($projectRoot); editorSessionId='live-session'; editorProcessId=$PID } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/exporter-ready.json') -Encoding UTF8

    $liveJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $liveResult = & $client -Operation editorStatus -UnityProjectRoot $projectRoot
    Wait-Job $liveJob | Out-Null; Remove-Job $liveJob
    Assert-True ($liveResult.freshness.kind -eq 'live') 'A newly exported response must be live'
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force

    $oldExporterJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $rejected = $false
    try { & $client -Operation editorStatus -UnityProjectRoot $projectRoot -VerifyBundledExporter -DisableCliRecovery | Out-Null }
    catch { if ($_.Exception.Message -notmatch 'exporter_version_pending') { throw }; $rejected = $true }
    Wait-Job $oldExporterJob | Out-Null; Remove-Job $oldExporterJob
    Assert-True $rejected 'Installation verification must reject an earlier exporter still loaded after a file update'
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $queryPath = Join-Path $testRoot 'query-with-spaces.json'
    Set-Content -LiteralPath $queryPath -Value '{"scenePath":"Assets/Fixture.unity","objectName":"XR - ALUMAPRO","componentTypes":["UnityEngine.Collider"]}' -Encoding UTF8
    $cachedJob = Start-FakeExporter -Root $projectRoot -RequestCount 2 -TargetProvenance cached
    $cachedLiveResult = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -QueryJsonPath $queryPath
    Wait-Job $cachedJob | Out-Null; Remove-Job $cachedJob
    Assert-True ($cachedLiveResult.freshness.kind -eq 'cached') 'An exact reuse in a verified live session must be cached'
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force

    $statusJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $statusResult = & $client -Operation editorStatus -UnityProjectRoot $projectRoot
    Wait-Job $statusJob | Out-Null; Remove-Job $statusJob
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $tokenJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $tokenResult = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -StatusToken $statusResult.statusToken -MaxResults 7 -MaxSerializedNodes 11 -MaxArrayElements 3
    Wait-Job $tokenJob | Out-Null; Remove-Job $tokenJob
    Assert-True ($tokenResult.statusBarrier.kind -eq 'token') 'A valid status token must skip the repeated status barrier'
    $tokenRequest = Get-Content -Raw -LiteralPath $tokenResult.responsePath | ConvertFrom-Json
    Assert-True ($tokenRequest.request.limits.maxResults -eq 7 -and $tokenRequest.request.limits.maxSerializedNodes -eq 11 -and $tokenRequest.request.limits.maxArrayElements -eq 3) 'Typed limit flags must populate the request limits object'

    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $sessionQueryPath = Join-Path $testRoot 'session-query.json'
    $sessionQueriesPath = Join-Path $testRoot 'session-queries.json'
    Set-Content -LiteralPath $sessionQueryPath -Value '{"scenePath":"Assets/Fixture.unity","objectName":"XR - ALUMAPRO","componentTypes":["UnityEngine.Collider"]}' -Encoding UTF8
    @(
        [ordered]@{ operation = 'descendantComponents'; queryFile = $sessionQueryPath; limits = [ordered]@{ maxResults = 7 } },
        [ordered]@{ operation = 'descendantComponents'; query = [ordered]@{ scenePath = 'Assets/Fixture.unity'; objectName = 'Second Target' }; timeoutSeconds = 5 }
    ) | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $sessionQueriesPath -Encoding UTF8
    $sessionJob = Start-FakeExporter -Root $projectRoot -RequestCount 3
    $sessionResult = & $sessionClient -UnityProjectRoot $projectRoot -QueriesJsonPath $sessionQueriesPath -MaxOperations 4
    Wait-Job $sessionJob | Out-Null; Remove-Job $sessionJob
    Assert-True ($sessionResult.success -and $sessionResult.queries.Count -eq 2) 'A session must return all query sub-results in one structured summary'
    Assert-True ($sessionResult.statusBarrier.kind -eq 'fresh' -and $sessionResult.queries[0].statusBarrier.kind -eq 'token') 'A session must negotiate one fresh barrier and reuse its token'
    Assert-True ($sessionResult.clientSummaryVersion -eq '1' -and $sessionResult.queries[0].clientSummaryVersion -eq '1') 'Session summaries must expose a stable client summary version'
    Assert-True ($sessionResult.timings.statusBarrierMs -ge 0 -and $sessionResult.timings.responseWaitMs -ge 0 -and $sessionResult.queries[0].statusTokenAgeSeconds -ge 0) 'Session summaries must expose status age and client timing diagnostics'
    $sessionRequests = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File)
    Assert-True ($sessionRequests.Count -eq 3) 'A two-query session must submit exactly one status request and two query requests'

    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $skipJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $skipResult = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -SkipStatusBarrier
    Wait-Job $skipJob | Out-Null; Remove-Job $skipJob
    Assert-True ($skipResult.statusBarrier.kind -eq 'skipped' -and -not $skipResult.freshness.runtimeFresh) 'Skipping the status barrier must be explicitly marked non-runtime-fresh'

    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $targetJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $targetResult = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -TargetJsonPath $queryPath -SkipStatusBarrier
    Wait-Job $targetJob | Out-Null; Remove-Job $targetJob
    $targetRequest = Get-Content -Raw -LiteralPath $targetResult.responsePath | ConvertFrom-Json
    Assert-True ($targetRequest.request.query.objectName -eq 'XR - ALUMAPRO' -and $targetRequest.request.query.scenePath -eq 'Assets/Fixture.unity') 'TargetJsonPath must merge copied identity fields into the query'

    Import-Module (Join-Path (Split-Path $client -Parent) 'agent-context-client.psm1') -Force
    $resolved = Resolve-AgentContextProjectRoot -StartPath (Join-Path $projectRoot 'Assets')
    Assert-Equal $projectRoot $resolved 'Client resolves a project from a nested start path'
    $invalidRoot = $false
    try { Resolve-AgentContextProjectRoot -StartPath $testRoot -UnityProjectRoot $testRoot }
    catch { $invalidRoot = $_.Exception.Message -match 'not a Unity project' }
    Assert-True $invalidRoot 'Explicit invalid roots must not fall back to discovery'
    $invalidFields = $false
    try { & $client -UnityProjectRoot $projectRoot -Operation objectDetails -QueryJson '{"fieldPaths":["count"]}' }
    catch { $invalidFields = $_.Exception.Data['category'] -eq 'invalid_field_paths' }
    Assert-True $invalidFields 'Missing projection fails locally before submitting an unidentifiable request'
    Assert-AgentContextFieldSelection ([pscustomobject]@{fieldPaths=@('count');include=@('components.serializedFields')})
    $identityReady = [pscustomobject]@{ editorSessionId='live-session'; editorProcessId=$PID }
    $identityResponse = Get-Content -Raw -LiteralPath $liveResult.responsePath | ConvertFrom-Json
    foreach ($field in @('schemaVersion','projectPath','editorSessionId','editorProcessId','requestId')) {
        $bad = ($identityResponse | ConvertTo-Json -Depth 20 | ConvertFrom-Json)
        if ($field -eq 'requestId') { $bad.request.requestId = 'wrong' }
        elseif ($field -eq 'editorProcessId') { $bad.editorProcessId = 2147483647 }
        else { $bad.$field = 'wrong' }
        $rejected = $false
        try { Assert-AgentContextResponseIdentity -Response $bad -Ready $identityReady -Root $projectRoot -RequestId $identityResponse.request.requestId }
        catch { $rejected = $_.Exception.Message -match 'editor_session_mismatch' }
        Assert-True $rejected "Response identity mismatch in $field must be rejected"
    }
    $statusDetails = Get-Content -Raw -LiteralPath $liveResult.outputPaths[0] | ConvertFrom-Json
    foreach ($field in @('schemaVersion','projectPath','editorSessionId','editorProcessId','statusToken')) {
        $bad = ($statusDetails | ConvertTo-Json -Depth 20 | ConvertFrom-Json)
        if ($field -eq 'editorProcessId') { $bad.editorProcessId = 2147483647 } else { $bad.$field = 'wrong' }
        $rejected = $false
        try { Assert-AgentContextStatusIdentity -Details $bad -Ready $identityReady -Root $projectRoot -FreshnessSeconds 300 }
        catch { $rejected = $true }
        Assert-True $rejected "Status identity mismatch in $field must be rejected"
    }
    # UTC and offset timestamps must retain their instant after JSON date conversion.
    $tokenReady=[pscustomobject]@{editorSessionId='live-session';editorProcessId=$PID}
    foreach($captured in @([DateTime]::UtcNow.ToString('o'),[DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(9)).ToString('o'),[DateTime]::UtcNow.AddMinutes(-5).ToString('o'))){
        $payload=[ordered]@{schemaVersion='3.0';sessionId='live-session';editorProcessId=$PID;capturedAtUtc=$captured;operations=@('editorStatus')}|ConvertTo-Json -Compress
        $token=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
        $expectedExpired=([DateTimeOffset]::Parse($captured).UtcDateTime -lt [DateTime]::UtcNow.AddMinutes(-1))
        $expired=$false
        try {$fresh=Assert-AgentContextStatusTokenFresh -Token $token -Ready $tokenReady -RequestedOperation editorStatus -FreshnessSeconds 30}
        catch {if($_.Exception.Message -notmatch 'status_token_expired'){throw};$expired=$true}
        Assert-True ($expired -eq $expectedExpired) 'Token freshness preserves UTC and offset timestamps'
        if(-not $expired){Assert-True ($fresh.ageSeconds -lt 5) 'Fresh token age reflects the actual instant'}
    }
    $contextRoot = Join-Path $projectRoot 'Library/AgentContext'
    $readyPath = Join-Path $contextRoot 'exporter-ready.json'
    $ready = Get-Content -Raw -LiteralPath $readyPath | ConvertFrom-Json
    $ready | Add-Member -NotePropertyName heartbeatAtUtc -NotePropertyValue ([DateTime]::UtcNow.AddMinutes(-30).ToString('o'))
    $ready | ConvertTo-Json | Set-Content -LiteralPath $readyPath -Encoding UTF8
    $health = Get-AgentContextBridgeDiagnostics -ContextRoot $contextRoot
    Assert-True ($health.heartbeatState -eq 'stale' -and $health.recordedProcessVisible) 'A live process with a stale heartbeat must be distinguished from a closed Editor'
    $ready.heartbeatAtUtc = [DateTime]::UtcNow.ToString('o')
    $ready | ConvertTo-Json | Set-Content -LiteralPath $readyPath -Encoding UTF8
    $health = Get-AgentContextBridgeDiagnostics -ContextRoot $contextRoot
    Assert-True ($health.heartbeatState -eq 'recent' -and $health.readinessMatchesProject) 'Current heartbeat and project identity must be reported'
    $diagnosticClient = Join-Path (Split-Path $client -Parent) 'get-agent-context-diagnostics.ps1'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $probeJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $diagnostic = (& $diagnosticClient -UnityProjectRoot $projectRoot -Probe | Out-String) | ConvertFrom-Json
    Wait-Job $probeJob | Out-Null; Remove-Job $probeJob
    Assert-True ($diagnostic.statusProbe.responded) 'Diagnostics must prove responsiveness with a fresh status response'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    foreach ($helper in @($client, $sessionClient)) {
        $timeoutFailed = $false
        try {
            if ($helper -eq $client) { & $helper -Operation editorStatus -UnityProjectRoot $projectRoot -TimeoutSeconds 1 | Out-Null }
            else { & $helper -UnityProjectRoot $projectRoot -QueriesJsonPath $sessionQueriesPath -TimeoutSeconds 1 | Out-Null }
        } catch {
            $timeoutFailed = $_.Exception.Message -match 'response_timeout.*Bridge diagnostics'
        }
        Assert-True $timeoutFailed 'Timeouts must retain a machine-readable category and bridge diagnostics'
    }
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $ready.editorProcessId = 2147483647
    $ready | ConvertTo-Json | Set-Content -LiteralPath $readyPath -Encoding UTF8
    $health = Get-AgentContextBridgeDiagnostics -ContextRoot $contextRoot
    Assert-True (-not $health.recordedProcessVisible -and $health.processCheckError) 'Failed PID lookups must preserve the underlying error'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $hiddenJob = Start-FakeExporter -Root $projectRoot -RequestCount 1 -StatusProcessId 2147483647
    $hiddenResult = & $client -Operation editorStatus -UnityProjectRoot $projectRoot
    Wait-Job $hiddenJob | Out-Null; Remove-Job $hiddenJob
    Assert-True ($hiddenResult.success -and $hiddenResult.runtimeFresh) 'An invisible PID must not prevent a matching fresh status response'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $hiddenJob = Start-FakeExporter -Root $projectRoot -RequestCount 2 -StatusProcessId 2147483647
    $hiddenSession = & $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents"}]'
    Wait-Job $hiddenJob | Out-Null; Remove-Job $hiddenJob
    Assert-True ($hiddenSession.success -and $hiddenSession.runtimeFresh) 'A session must work when its matching Editor PID is invisible'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $mismatchJob = Start-FakeExporter -Root $projectRoot -RequestCount 1 -StatusProcessId $PID
    $mismatchFailed = $false
    try { & $client -Operation editorStatus -UnityProjectRoot $projectRoot -DisableCliRecovery | Out-Null }
    catch { $mismatchFailed = $_.Exception.Message -match 'editor_session_mismatch' }
    Wait-Job $mismatchJob | Out-Null; Remove-Job $mismatchJob
    Assert-True $mismatchFailed 'A response from a different process must not be runtime fresh'
    Get-ChildItem -LiteralPath (Join-Path $contextRoot 'Requests') -Filter '*.request.json' -File | Remove-Item -Force
    Set-Content -LiteralPath $readyPath -Value '{broken'
    $health = Get-AgentContextBridgeDiagnostics -ContextRoot $contextRoot
    Assert-True ($health.readinessState -eq 'malformed' -and $health.errors.Count -gt 0) 'Malformed readiness must remain diagnosable'
    Remove-Item -LiteralPath $readyPath
    $health = Get-AgentContextBridgeDiagnostics -ContextRoot $contextRoot
    Assert-True ($health.readinessState -eq 'missing') 'Missing readiness must be reported without failing diagnostics'
    $ready.editorProcessId = $PID
    $ready | ConvertTo-Json | Set-Content -LiteralPath $readyPath -Encoding UTF8

    $failed = $false
    (Get-Content -Raw -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/exporter-ready.json') | ConvertFrom-Json) | ForEach-Object { $_.schemaVersion = '2.0'; $_ } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/exporter-ready.json') -Encoding UTF8
    try { & $client -Operation editorStatus -StartPath (Join-Path $testRoot 'nested') | Out-Null } catch { $failed = $_.Exception.Message -match 'install-project.ps1 -Force' }
    Assert-True $failed 'Schema mismatch must provide actionable forced reinstall guidance'
    $ready.schemaVersion='3.0';$ready.editorProcessId=$PID;$ready | ConvertTo-Json | Set-Content -LiteralPath $readyPath -Encoding UTF8
    # Exercise process transport and the fresh exporter barrier together.
    $cliSource=@'
using System;
using System.IO;
public class ClientRecoveryCli {
 public static int Main(string[] args){
  File.AppendAllText(Environment.GetEnvironmentVariable("CLIENT_CLI_LOG"),String.Join(" ",args)+Environment.NewLine);
  if(args[0]=="--version"){Console.Write("1.0.0-beta.13");return 0;}
  if(Array.IndexOf(args,"--help")>=0){Console.Write("Usage: unity "+args[0]+" [options]\n--project-path <path> --format <format> --non-interactive");return 0;}
  string project=Environment.GetEnvironmentVariable("CLIENT_CLI_ROOT").Replace("\\","\\\\");
  if(Environment.GetEnvironmentVariable("CLIENT_CLI_BLOCKED")=="1"){
   Console.Write("{\"success\":false,\"errors\":[{\"code\":\"STATUS_BLOCKED_BY_DIALOG\",\"message\":\"Editor blocked by save prompt\"}],\"data\":{\"instances\":[{\"project\":\""+project+"\",\"pid\":"+Environment.GetEnvironmentVariable("CLIENT_CLI_PID")+",\"state\":\"starting\",\"role\":\"editor\",\"blockedBy\":{\"level\":\"modal\",\"title\":\"Save scene?\"}}]}}");return 1;
  }
  Console.Write("{\"success\":true,\"data\":{\"instances\":[{\"project\":\""+project+"\",\"pid\":"+Environment.GetEnvironmentVariable("CLIENT_CLI_PID")+",\"state\":\"ready\",\"role\":\"editor\"}]}}");return 0;
 }
}
'@
    $fakeCli=Join-Path $testRoot 'recovery-unity.exe';New-FixtureExecutable -Source $cliSource -OutputPath $fakeCli
    $env:CLIENT_CLI_LOG=Join-Path $testRoot 'recovery-cli.log';$env:CLIENT_CLI_ROOT=$projectRoot;$env:CLIENT_CLI_PID=[string]$PID

    # A CLI on an isolated child PATH makes invocation observable. Healthy
    # requests and local-only diagnostics must not invoke it.
    $cliSpyDirectory = Join-Path $testRoot 'cli-spy-path'
    New-Item -ItemType Directory -Path $cliSpyDirectory | Out-Null
    Copy-Item -LiteralPath $fakeCli -Destination (Join-Path $cliSpyDirectory $(if ($IsWindows) { 'unity.exe' } else { 'unity' }))
    Get-ChildItem -LiteralPath (Split-Path $fakeCli -Parent) -File | Where-Object Extension -in '.dll', '.json' | Copy-Item -Destination $cliSpyDirectory
    $cliSpyLog = Join-Path $testRoot 'healthy-cli-discovery.log'
    $childOutputPath = Join-Path $testRoot 'healthy-no-cli-output.json'
    $childScriptPath = Join-Path $testRoot 'healthy-no-cli-child.ps1'
    @'
    param([string]$Client, [string]$Diagnostics, [string]$Project, [string]$OutputPath, [string]$ExpectedCli)
$ErrorActionPreference = 'Stop'
$foundCli = Get-Command $(if ($IsWindows) { 'unity.exe' } else { 'unity' }) -CommandType Application -ErrorAction Stop | Select-Object -First 1
if ([IO.Path]::GetFullPath($foundCli.Source) -ine [IO.Path]::GetFullPath($ExpectedCli)) { throw 'The child PATH did not resolve the expected Unity CLI spy.' }
$live = & $Client -Operation editorStatus -UnityProjectRoot $Project
$local = (& $Diagnostics -UnityProjectRoot $Project | Out-String) | ConvertFrom-Json
[ordered]@{ live = $live; local = $local } | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
'@ | Set-Content -LiteralPath $childScriptPath -Encoding UTF8
    $childStart = [Diagnostics.ProcessStartInfo]::new((Get-AgentPowerShellPath))
    $childStart.UseShellExecute = $false
    $childStart.ArgumentList.Add('-NoProfile')
    $childStart.ArgumentList.Add('-ExecutionPolicy')
    $childStart.ArgumentList.Add('Bypass')
    $childStart.ArgumentList.Add('-File')
    $childStart.ArgumentList.Add($childScriptPath)
    $childStart.ArgumentList.Add($client)
    $childStart.ArgumentList.Add($diagnosticClient)
    $childStart.ArgumentList.Add($projectRoot)
    $childStart.ArgumentList.Add($childOutputPath)
    $childStart.ArgumentList.Add((Join-Path $cliSpyDirectory $(if ($IsWindows) { 'unity.exe' } else { 'unity' })))
    $childStart.Environment['PATH'] = $cliSpyDirectory
    $childStart.Environment['CLIENT_CLI_LOG'] = $cliSpyLog
    $childStart.Environment['CLIENT_CLI_ROOT'] = $projectRoot
    $childStart.Environment['CLIENT_CLI_PID'] = [string]$PID
    $childStart.Environment['CLIENT_CLI_BLOCKED'] = '0'
    $liveFixtureJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $childProcess = [Diagnostics.Process]::new()
    $childProcess.StartInfo = $childStart
    try {
        if (-not $childProcess.Start()) { throw 'Could not start the isolated client process.' }
        if (-not $childProcess.WaitForExit(30000)) {
            $childProcess.Kill($true)
            [void]$childProcess.WaitForExit(1000)
            throw 'The isolated dependency-free client process timed out.'
        }
        Assert-True ($childProcess.ExitCode -eq 0 -and (Test-Path -LiteralPath $childOutputPath -PathType Leaf)) 'Healthy live request and local diagnostics must run with a CLI available only on the child PATH'
    }
    finally {
        $childProcess.Dispose()
        Wait-Job $liveFixtureJob | Out-Null
        Remove-Job $liveFixtureJob
    }
    $childResult = Get-Content -Raw -LiteralPath $childOutputPath | ConvertFrom-Json
    Assert-True ($childResult.live.success -and $childResult.local.statusProbe.attempted -eq $false -and $null -eq $childResult.local.cli) 'Healthy live use and local diagnostics must succeed without opting into CLI diagnostics'
    Assert-True (-not (Test-Path -LiteralPath $cliSpyLog)) 'Healthy live use and local diagnostics must not invoke an available Unity CLI'
    $healthyRequests = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File)
    Assert-True ($healthyRequests.Count -eq 1) 'Local diagnostics must not submit a status request unless Probe is requested'
    Assert-Equal $manifestHash (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash 'Healthy live use and local diagnostics must leave the package manifest unchanged'

    $missingCliPath = Join-Path $testRoot 'unity-cli-not-installed.exe'
    foreach ($mode in @('oneShot', 'session')) {
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job = Start-FakeExporter -Root $projectRoot -RequestCount 3 -FirstStatusBusy
        try {
            if ($mode -eq 'oneShot') {
                $r = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $missingCliPath -TimeoutSeconds 3
            }
            else {
                $r = & $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents"}]' -UnityCliPath $missingCliPath -TimeoutSeconds 3
            }
            $recoveryDiagnostics = $r.cliRecovery.diagnostics
            Assert-True ($r.success -and $r.runtimeFresh -and $r.cliRecovery.attempted -and $recoveryDiagnostics.classification -eq 'unavailable' -and -not $recoveryDiagnostics.pipelineVisible) "$mode must recover through a fresh exporter barrier when both optional dependencies are absent"
            $requests = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json })
            Assert-True (@($requests | Where-Object operation -eq 'editorStatus').Count -eq 2 -and @($requests | Where-Object operation -eq 'descendantComponents').Count -eq 1) "$mode dependency-free recovery must use two status barriers and submit the query once"
            Assert-True (($recoveryDiagnostics.errors -join ' ') -match 'CLI unavailable') "$mode must report missing CLI as supplemental diagnostics while bridge recovery succeeds"
            Assert-Equal $manifestHash (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash "$mode dependency-free recovery must leave Packages/manifest.json unchanged"
        }
        finally { Wait-Job $job | Out-Null; Remove-Job $job }
    }

    foreach ($mode in @('oneShot', 'session')) {
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job = Start-FakeExporter -Root $projectRoot -RequestCount 2 -DropQuery
        try {
            if ($mode -eq 'oneShot') {
                $failure = $null
                try { & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $missingCliPath -TimeoutSeconds 1 | Out-Null } catch { $failure = $_ }
                $failed = $null -ne $failure -and $failure.Exception.Message -match '^response_timeout:.*CLI diagnostics'
            }
            else {
                $r = & $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents","timeoutSeconds":1}]' -UnityCliPath $missingCliPath -TimeoutSeconds 2
                $failed = -not $r.success -and $r.queries[0].errorCategory -eq 'response_timeout' -and $r.cliRecovery.diagnostics.classification -eq 'unavailable'
            }
            $requests = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | ForEach-Object { Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json })
            Assert-True ($failed -and @($requests | Where-Object operation -eq 'editorStatus').Count -eq 1 -and @($requests | Where-Object operation -eq 'descendantComponents').Count -eq 1) "$mode must preserve response_timeout and never resubmit a timed-out query when CLI is absent"
            Assert-Equal $manifestHash (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash "$mode timeout diagnostics must leave Packages/manifest.json unchanged"
        }
        finally { Wait-Job $job | Out-Null; Remove-Job $job }
    }

    $env:CLIENT_CLI_BLOCKED='1'
    $diagnostic=(& $diagnosticClient -UnityProjectRoot $projectRoot -IncludeCli -WaitUntilReady -UnityCliPath $fakeCli | Out-String) | ConvertFrom-Json
    Assert-True ($diagnostic.cli.errorCategory -eq 'editor_blocked_by_dialog' -and $diagnostic.cli.blockedBy.title -eq 'Save scene?' -and (Get-Content -Raw $env:CLIENT_CLI_LOG) -notmatch '--until-ready') 'Explicit diagnostics preserve dialog details and skip readiness waiting'
    $env:CLIENT_CLI_BLOCKED='0';Remove-Item -LiteralPath $env:CLIENT_CLI_LOG
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
    $job=Start-FakeExporter -Root $projectRoot -RequestCount 1
    try {
        & $client -Operation editorStatus -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $env:CLIENT_CLI_LOG)) 'Healthy exporter status performs no CLI work'
    }finally{Wait-Job $job|Out-Null;Remove-Job $job}
    foreach($scenario in @('disabled','playing')){
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job=Start-FakeExporter -Root $projectRoot -RequestCount 1 -FirstStatusBusy:($scenario -eq 'disabled') -FirstStatusPlaying:($scenario -eq 'playing')
        try {
            $failed=$false
            try{& $client -Operation editorStatus -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli -DisableCliRecovery:($scenario -eq 'disabled') | Out-Null}catch{$failed=$true}
            Assert-True ($failed -and -not (Test-Path -LiteralPath $env:CLIENT_CLI_LOG)) 'Disabled recovery and Play mode never invoke CLI'
        }finally{Wait-Job $job|Out-Null;Remove-Job $job}
    }
    foreach($mode in @('oneShot','session')){
        $env:CLIENT_CLI_BLOCKED='1';Clear-Content $env:CLIENT_CLI_LOG -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job=Start-FakeExporter -Root $projectRoot -RequestCount 1 -FirstStatusBusy
        try {
            $failure=$null
            try {
                if($mode -eq 'oneShot'){& $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli -TimeoutSeconds 2 | Out-Null}
                else{& $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents"}]' -UnityCliPath $fakeCli -TimeoutSeconds 2 | Out-Null}
            }catch{$failure=$_}
            Assert-True ($failure.Exception.Message -match '^editor_blocked_by_dialog:.*Save scene\?.*Original failure:.*editor_not_idle') 'Blocked recovery names dialog and preserves the original bridge failure'
            $requests=@(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File)
            Assert-True ($requests.Count -eq 1 -and (Get-Content -Raw $env:CLIENT_CLI_LOG) -notmatch '--until-ready') 'Blocked recovery sends no readiness wait or bridge retry'
        }finally{Wait-Job $job|Out-Null;Remove-Job $job}
        $env:CLIENT_CLI_BLOCKED='0'
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job=Start-FakeExporter -Root $projectRoot -RequestCount 2
        try {
            if($mode -eq 'oneShot'){$r=& $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli -TimeoutSeconds 2}
            else{$r=& $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents"}]' -UnityCliPath $fakeCli -TimeoutSeconds 2}
            Assert-True ($r.success -and $r.runtimeFresh) 'New request after dialog resolution performs the fresh exporter status barrier'
            $requests=@(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | ForEach-Object {Get-Content -Raw $_.FullName|ConvertFrom-Json})
            Assert-True (@($requests | Where-Object operation -eq 'editorStatus').Count -eq 1) 'Resolution never reuses CLI readiness as exporter freshness'
        }finally{Wait-Job $job|Out-Null;Remove-Job $job}
    }
    foreach($mode in @('oneShot','session')){
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job=Start-FakeExporter -Root $projectRoot -RequestCount 3 -FirstStatusBusy
        try {
            if($mode -eq 'oneShot'){$r=& $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli -TimeoutSeconds 3}
            else{$r=& $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents"}]' -UnityCliPath $fakeCli -TimeoutSeconds 3}
            Assert-True ($r.success -and $r.runtimeFresh -and $r.cliRecovery.attempted) 'Busy status recovers through CLI and fresh exporter barrier'
            Assert-True ($null -eq ((Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json).dependencies.'com.unity.pipeline')) 'CLI-based recovery must remain functional without the Pipeline package'
            Assert-Equal $manifestHash (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash 'CLI-based recovery must not install or alter Pipeline'
            $requests=@(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | ForEach-Object {Get-Content -Raw $_.FullName|ConvertFrom-Json})
            Assert-True (@($requests|Where-Object operation -eq 'editorStatus').Count -eq 2 -and @($requests|Where-Object operation -eq 'descendantComponents').Count -eq 1) 'One recovery barrier without duplicated query'
        } finally {Wait-Job $job | Out-Null;Remove-Job $job}
    }
    foreach($mode in @('oneShot','session')){
        $env:CLIENT_CLI_BLOCKED='1'
        Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | Remove-Item -Force
        $job=Start-FakeExporter -Root $projectRoot -RequestCount 2 -DropQuery
        try {
            $failed=$false
            if($mode -eq 'oneShot'){try{& $client -Operation descendantComponents -UnityProjectRoot $projectRoot -UnityCliPath $fakeCli -TimeoutSeconds 1 | Out-Null}catch{$failed=$_.Exception.Message -match 'response_timeout'}}
            else{$r=& $sessionClient -UnityProjectRoot $projectRoot -QueriesJson '[{"operation":"descendantComponents","timeoutSeconds":1}]' -UnityCliPath $fakeCli -TimeoutSeconds 2;$failed=-not $r.success -and $r.queries[0].errorCategory -eq 'response_timeout' -and $r.cliRecovery.diagnostics.errorCategory -eq 'editor_blocked_by_dialog'}
            $requests=@(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Library/AgentContext/Requests') -Filter '*.request.json' -File | ForEach-Object {Get-Content -Raw $_.FullName|ConvertFrom-Json})
            Assert-True ($failed -and @($requests|Where-Object operation -eq 'descendantComponents').Count -eq 1) 'Unknown timed-out query outcome is never resubmitted'
        }finally{Wait-Job $job|Out-Null;Remove-Job $job}
    }
    Remove-Item Env:CLIENT_CLI_LOG,Env:CLIENT_CLI_ROOT,Env:CLIENT_CLI_PID,Env:CLIENT_CLI_BLOCKED -ErrorAction SilentlyContinue
    Write-Host "Unity Scene Context client tests passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolvedTestRoot.StartsWith($resolvedTemp, (Get-AgentPathComparison)) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
