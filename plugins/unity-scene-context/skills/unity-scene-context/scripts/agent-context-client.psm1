#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
function Get-AgentContextBridgeDiagnostics {
    param([Parameter(Mandatory = $true)][string]$ContextRoot)
    $info = [ordered]@{ contextRoot = $ContextRoot; capturedAtUtc = [DateTime]::UtcNow.ToString('o'); readinessState = 'missing'; readinessMatchesProject = $false; readinessSchemaSupported = $false; recordedEditorProcessId = $null; recordedProcessVisible = $false; recordedProcessName = $null; processCheckError = $null; heartbeatState = 'unknown'; heartbeatAtUtc = $null; heartbeatAgeSeconds = $null; editorState = $null; visibleUnityProcessIds = @(); errors = @() }
    try {
        $path = Join-Path $ContextRoot 'exporter-ready.json'
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $info.readinessState = 'malformed'
            $ready = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
            $info.readinessState = 'readable'
            $project = Split-Path (Split-Path $ContextRoot -Parent) -Parent
            $info.readinessMatchesProject = (Test-AgentPathEqual $ready.projectPath $project)
            $info.readinessSchemaSupported = $ready.schemaVersion -eq $script:RequiredSchemaVersion
            $info.recordedEditorProcessId = $ready.editorProcessId
            try {
                $process = Get-Process -Id ([int]$ready.editorProcessId) -ErrorAction Stop
                $info.recordedProcessVisible = $true
                $info.recordedProcessName = $process.ProcessName
            } catch { $info.processCheckError = $_.Exception.Message }
            if ($ready.heartbeatAtUtc) {
                $info.heartbeatAtUtc = $ready.heartbeatAtUtc
                $age = ([DateTime]::UtcNow - ([DateTime]$ready.heartbeatAtUtc).ToUniversalTime()).TotalSeconds
                $info.heartbeatAgeSeconds = [Math]::Round($age, 1)
                $info.heartbeatState = if ($age -lt -5) { 'clock_mismatch' } elseif ($age -gt 20) { 'stale' } else { 'recent' }
            }
            $info.editorState = [ordered]@{ isCompiling = $ready.isCompiling; isUpdating = $ready.isUpdating; isPlaying = $ready.isPlaying; isProcessingRequest = $ready.isProcessingRequest }
        }
    } catch { $info.errors += $_.Exception.Message }
    try { $info.visibleUnityProcessIds = @(Get-Process -Name Unity -ErrorAction Stop | ForEach-Object { $_.Id }) }
    catch { $info.errors += $_.Exception.Message }
    [pscustomobject]$info
}

$script:RequiredSchemaVersion = '3.0'
$script:ClientSummaryVersion = '1'

function ConvertTo-AgentContextNormalizedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    (ConvertTo-AgentFullPath $Path)
}

function New-AgentContextClientException {
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Message,
        $Details = $null
    )
    $exception = New-Object System.Exception ("{0}: {1}" -f $Category, $Message)
    $exception.Data['category'] = $Category
    if ($null -ne $Details) { $exception.Data['details'] = $Details }
    return $exception
}

function Throw-AgentContextClientError {
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Message,
        $Details = $null
    )
    throw (New-AgentContextClientException -Category $Category -Message $Message -Details $Details)
}

function Read-AgentContextJsonObject {
    param([Parameter(Mandatory = $true)][string]$Json, [Parameter(Mandatory = $true)][string]$Name)
    try { return ($Json | ConvertFrom-Json) }
    catch { Throw-AgentContextClientError -Category 'malformed_query' -Message ("{0} must be valid JSON: {1}" -f $Name, $_.Exception.Message) }
}

function Read-AgentContextJsonFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Throw-AgentContextClientError -Category 'missing_query_file' -Message ("{0} does not exist: {1}" -f $Name, $Path)
    }
    Read-AgentContextJsonObject -Json (Get-Content -Raw -LiteralPath $Path) -Name $Name
}

function Assert-AgentContextFieldSelection {
    param($Query)
    # An invalid projection can fail before the exporter echoes the request ID.
    if ($Query.fieldPaths.Count -gt 0 -and -not $Query.include.Count) {
        Throw-AgentContextClientError -Category 'invalid_field_paths' -Message 'fieldPaths requires serializedFields, references, or all in include. Use componentTypes separately from fieldPaths.'
    }
}

function Resolve-AgentContextProjectRoot {
    param(
        [string]$UnityProjectRoot,
        [Parameter(Mandatory = $true)][string]$StartPath,
        [switch]$AllowLegacyProjectRoot
    )
    $resolver = Join-Path $PSScriptRoot 'resolve-unity-project-root.ps1'
    if (-not (Test-Path -LiteralPath $resolver -PathType Leaf)) {
        Throw-AgentContextClientError -Category 'client_missing' -Message ("Unity root resolver is missing: {0}" -f $resolver)
    }
    # Restricted Windows shells may deny the pipe used to launch a second pwsh.
    try {
        $root = & $resolver -StartPath $StartPath -UnityProjectRoot $UnityProjectRoot -AllowLegacyProjectRoot:$AllowLegacyProjectRoot
    } catch {
        Throw-AgentContextClientError -Category 'invalid_project_root' -Message $_.Exception.Message
    }
    if ([string]::IsNullOrWhiteSpace($root)) { Throw-AgentContextClientError -Category 'invalid_project_root' -Message 'Unity project root resolution returned no path.' }
    ConvertTo-AgentContextNormalizedPath $root
}

function Get-AgentContextDirectories {
    param([Parameter(Mandatory = $true)][string]$Root)
    $context = Assert-AgentPathWithinRoot -Root $Root -Path (Join-Path $Root 'Library/AgentContext')
    foreach ($name in @('Requests', 'Responses', 'Results')) {
        $directory = Assert-AgentPathWithinRoot -Root $Root -Path (Join-Path $context $name)
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    [pscustomobject]@{
        Root = $context
        Requests = Join-Path $context 'Requests'
        Responses = Join-Path $context 'Responses'
        Results = Join-Path $context 'Results'
        Manifest = Join-Path $context 'artifact-manifest.json'
    }
}

function Get-AgentContextBundledExporterVersion {
    $source = Join-Path $PSScriptRoot '../assets/unity/Editor/AgentContext/AgentSceneSnapshotExporter.cs'
    if ((Get-Content -LiteralPath $source -Raw) -cmatch 'private const string ExporterVersion = "([^"]+)";') {
        return $Matches[1]
    }
    throw 'Cannot identify the bundled Unity exporter version.'
}

function Assert-AgentContextExporterReady {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Directories)
    $sourceDirectory = Join-Path $Root 'Assets/Editor/AgentContext'
    foreach ($source in @('AgentSceneSnapshotExporter.cs', 'AgentSceneSnapshotExporter.Discovery.cs', 'AgentSceneSnapshotExporter.Artifacts.cs', 'AgentContextProjectionProvider.cs')) {
        if (-not (Test-Path -LiteralPath (Join-Path $sourceDirectory $source) -PathType Leaf)) {
            Throw-AgentContextClientError -Category 'exporter_not_ready' -Message ("Unity exporter source is missing: {0}" -f (Join-Path $sourceDirectory $source))
        }
    }
    $readyPath = Join-Path $Directories.Root 'exporter-ready.json'
    if (-not (Test-Path -LiteralPath $readyPath -PathType Leaf)) {
        Throw-AgentContextClientError -Category 'exporter_not_ready' -Message 'Exporter readiness is missing. Keep Unity open and focus the Editor until exporter-ready.json appears.'
    }
    try { $ready = Get-Content -Raw -LiteralPath $readyPath | ConvertFrom-Json }
    catch { Throw-AgentContextClientError -Category 'exporter_not_ready' -Message ("Exporter readiness is malformed: {0}" -f $_.Exception.Message) }
    if (-not (Test-AgentPathEqual ([string]$ready.projectPath) $Root)) {
        Throw-AgentContextClientError -Category 'exporter_not_ready' -Message ("Exporter readiness belongs to a different project: {0}" -f $ready.projectPath)
    }
    if ([string]$ready.schemaVersion -ne $script:RequiredSchemaVersion) {
        Throw-AgentContextClientError -Category 'unsupported_schema' -Message ("Exporter schema mismatch; this client requires {0} but found {1}. Pull the repository and run install-project.ps1 -Force, then let Unity compile." -f $script:RequiredSchemaVersion, $ready.schemaVersion)
    }
    if ([string]::IsNullOrWhiteSpace([string]$ready.editorSessionId) -or [int]$ready.editorProcessId -le 0) {
        Throw-AgentContextClientError -Category 'exporter_not_ready' -Message 'Exporter readiness is missing the Editor session or process ID.'
    }
    $ready
}

function Assert-AgentContextResponseIdentity {
    param($Response, $Ready, [string]$Root, [string]$RequestId)
    if ([string]$Response.schemaVersion -ne $script:RequiredSchemaVersion -or
        -not (Test-AgentPathEqual ([string]$Response.projectPath) $Root) -or
        [string]$Response.editorSessionId -cne [string]$Ready.editorSessionId -or
        [int]$Response.editorProcessId -ne [int]$Ready.editorProcessId -or
        [string]$Response.request.requestId -cne $RequestId) {
        Throw-AgentContextClientError -Category 'editor_session_mismatch' -Message 'Exporter response does not match the requested project, schema, session, process, or request.'
    }
}

function Assert-AgentContextStatusIdentity {
    param($Details, $Ready, [string]$Root, [int]$FreshnessSeconds)
    if ([string]$Details.schemaVersion -ne $script:RequiredSchemaVersion -or
        -not (Test-AgentPathEqual ([string]$Details.projectPath) $Root) -or
        [string]$Details.editorSessionId -cne [string]$Ready.editorSessionId -or
        [int]$Details.editorProcessId -ne [int]$Ready.editorProcessId) {
        Throw-AgentContextClientError -Category 'editor_session_mismatch' -Message 'Editor status does not match the readiness schema, session, or process.'
    }
    [void](Assert-AgentContextStatusTokenFresh -Token ([string]$Details.statusToken) -Ready $Ready -RequestedOperation 'editorStatus' -FreshnessSeconds $FreshnessSeconds)
}

function New-AgentContextRequestId { 'agent-{0}-{1}' -f (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'), ([Guid]::NewGuid().ToString('N').Substring(0, 10)) }

function Write-AgentContextAtomicJson {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Value)
    $temporary = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        $Value | ConvertTo-Json -Depth 30 -Compress | Set-Content -LiteralPath $temporary -Encoding UTF8 -NoNewline
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Get-AgentContextSafeResultPath {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Root)
    if (-not [IO.Path]::IsPathRooted($Path)) { Throw-AgentContextClientError -Category 'unsafe_output_path' -Message ("Exporter returned a non-absolute output path: {0}" -f $Path) }
    try { Assert-AgentPathWithinRoot -Root (Join-Path $Root 'Library/AgentContext/Results') -Path $Path }
    catch { Throw-AgentContextClientError -Category 'unsafe_output_path' -Message $_.Exception.Message }
}

function Wait-AgentContextResponse {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][int]$Seconds)
    $deadline = (Get-Date).ToUniversalTime().AddSeconds($Seconds)
    $waitWatch = [Diagnostics.Stopwatch]::StartNew()
    while ((Get-Date).ToUniversalTime() -lt $deadline) {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $parseWatch = [Diagnostics.Stopwatch]::StartNew()
            try {
                $response = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json
                $parseWatch.Stop()
                $waitWatch.Stop()
                return [pscustomobject]@{ Response = $response; WaitMs = [int]$waitWatch.ElapsedMilliseconds; ParseMs = [int]$parseWatch.ElapsedMilliseconds }
            }
            catch { $parseWatch.Stop() }
        }
        Start-Sleep -Milliseconds 250
    }
    $diagnostics = Get-AgentContextBridgeDiagnostics -ContextRoot (Split-Path (Split-Path $Path -Parent) -Parent)
    Throw-AgentContextClientError -Category 'response_timeout' -Message ("Timed out waiting for Unity response: {0}. Bridge diagnostics: {1}" -f $Path, ($diagnostics | ConvertTo-Json -Depth 6 -Compress)) -Details $diagnostics
}

function Invoke-AgentContextLiveEnvelope {
    param(
        [Parameter(Mandatory = $true)]$Directories,
        [Parameter(Mandatory = $true)]$Envelope,
        [Parameter(Mandatory = $true)][int]$Seconds
    )
    $requestPath = Join-Path $Directories.Requests ($Envelope.requestId + '.request.json')
    $responsePath = Join-Path $Directories.Responses ($Envelope.requestId + '.response.json')
    $writeWatch = [Diagnostics.Stopwatch]::StartNew()
    Write-AgentContextAtomicJson -Path $requestPath -Value $Envelope
    $writeWatch.Stop()
    $waited = Wait-AgentContextResponse -Path $responsePath -Seconds $Seconds
    $response = $waited.Response
    $queueDelayMs = 0
    $unityExecutionMs = 0
    try {
        $requested = ([DateTime]$response.requestedAtUtc).ToUniversalTime()
        $started = ([DateTime]$response.startedAtUtc).ToUniversalTime()
        $completed = ([DateTime]$response.completedAtUtc).ToUniversalTime()
        $queueDelayMs = [Math]::Max(0, [int]($started - $requested).TotalMilliseconds)
        $unityExecutionMs = [Math]::Max(0, [int]($completed - $started).TotalMilliseconds)
    }
    catch { }
    [pscustomobject]@{
        Response = $response
        ResponsePath = $responsePath
        Timings = [ordered]@{
            requestWriteMs = [int]$writeWatch.ElapsedMilliseconds
            requestQueueDelayMs = $queueDelayMs
            unityExecutionMs = $unityExecutionMs
            responseWaitMs = $waited.WaitMs
            responseParseMs = $waited.ParseMs
        }
    }
}

function Assert-AgentContextCapabilityRecord {
    param([Parameter(Mandatory = $true)]$StatusDetails, [Parameter(Mandatory = $true)][string]$RequestedOperation)
    if ($null -eq $StatusDetails.capabilities -or $script:RequiredSchemaVersion -notin @($StatusDetails.capabilities.supportedRequestSchemas)) {
        Throw-AgentContextClientError -Category 'unsupported_schema' -Message 'Exporter capabilities are schema-incompatible. Pull the repository and run install-project.ps1 -Force, then let Unity compile.'
    }
    if ($RequestedOperation -notin @($StatusDetails.capabilities.operations)) {
        Throw-AgentContextClientError -Category 'unsupported_operation' -Message ("The live exporter does not advertise operation '{0}'. Reinstall/update the project exporter." -f $RequestedOperation)
    }
}

function Get-AgentContextStatusTokenPayload {
    param([Parameter(Mandatory = $true)][string]$Token)
    try {
        $bytes = [Convert]::FromBase64String($Token)
        return ([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json)
    }
    catch { Throw-AgentContextClientError -Category 'status_token_invalid' -Message 'StatusToken is malformed; request a fresh editorStatus token.' }
}

function Assert-AgentContextStatusTokenFresh {
    param(
        [Parameter(Mandatory = $true)][string]$Token,
        [Parameter(Mandatory = $true)]$Ready,
        [Parameter(Mandatory = $true)][string]$RequestedOperation,
        [Parameter(Mandatory = $true)][int]$FreshnessSeconds
    )
    $payload = Get-AgentContextStatusTokenPayload -Token $Token
    if ($payload.schemaVersion -ne $script:RequiredSchemaVersion) {
        Throw-AgentContextClientError -Category 'status_token_session_mismatch' -Message 'StatusToken belongs to an incompatible exporter schema; request a fresh editorStatus token.'
    }
    if ($payload.sessionId -ne $Ready.editorSessionId -or [int]$payload.editorProcessId -ne [int]$Ready.editorProcessId) {
        Throw-AgentContextClientError -Category 'status_token_session_mismatch' -Message 'StatusToken belongs to a different exporter session or Editor process; request a fresh editorStatus token.'
    }
    # PowerShell 7 can deserialize dates as DateTime; stringifying loses Kind.
    try { $captured = ([DateTime]$payload.capturedAtUtc).ToUniversalTime() }
    catch { Throw-AgentContextClientError -Category 'status_token_invalid' -Message 'StatusToken has an invalid timestamp; request a fresh editorStatus token.' }
    $age = ((Get-Date).ToUniversalTime() - $captured).TotalSeconds
    if ($age -lt -5 -or $age -gt $FreshnessSeconds) {
        Throw-AgentContextClientError -Category 'status_token_expired' -Message ("StatusToken is older than the {0}-second freshness window; request a fresh editorStatus token." -f $FreshnessSeconds)
    }
    if ($RequestedOperation -notin @($payload.operations)) {
        Throw-AgentContextClientError -Category 'status_token_operation_mismatch' -Message ("StatusToken does not advertise operation '{0}'; request a fresh editorStatus token after updating the exporter." -f $RequestedOperation)
    }
    [pscustomobject]@{ kind = 'token'; runtimeFresh = $true; capturedAtUtc = $payload.capturedAtUtc; ageSeconds = [Math]::Max(0, [int]$age); editorSessionId = $payload.sessionId }
}

function Test-AgentContextJsonSubset {
    param($Wanted, $Actual)
    if ($null -eq $Wanted) { return $true }
    if ($Wanted -is [System.Array]) {
        if ($Actual -isnot [System.Array] -or $Wanted.Count -ne $Actual.Count) { return $false }
        for ($i = 0; $i -lt $Wanted.Count; $i++) {
            if (!(Test-AgentContextJsonSubset $Wanted[$i] $Actual[$i])) { return $false }
        }
        return $true
    }
    if ($Wanted -is [pscustomobject]) {
        foreach ($property in $Wanted.PSObject.Properties) {
            if ($null -eq $Actual -or $null -eq $Actual.PSObject.Properties[$property.Name]) { return $false }
            if (-not (Test-AgentContextJsonSubset $property.Value $Actual.PSObject.Properties[$property.Name].Value)) { return $false }
        }
        return $true
    }
    [string]$Wanted -eq [string]$Actual
}

function Find-AgentContextCachedResponse {
    param([Parameter(Mandatory = $true)]$Directories, [Parameter(Mandatory = $true)][string]$Project, [Parameter(Mandatory = $true)]$Envelope)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    # Offline inspection is opt-in. Only local response envelopes are authoritative,
    # even when a legacy manifest points at another checkout after a move.
    $matches = foreach ($file in Get-ChildItem -LiteralPath $Directories.Responses -Filter '*.response.json' -File -ErrorAction SilentlyContinue) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $path = $file.FullName
        try { $response = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json } catch { continue }
        if (!$response.success -or !$response.projectPath -or $response.request.operation -ne $Envelope.operation) { continue }
        if (-not (Test-AgentContextJsonSubset $Envelope.query $response.request.query)) { continue }
        if (-not (Test-AgentContextJsonSubset $Envelope.limits $response.request.limits)) { continue }
        if (-not (Test-AgentPathEqual ([string]$response.projectPath) $Project)) { continue }
        if (@($response.outputPaths | Where-Object { $_ -and !(Test-Path -LiteralPath $_ -PathType Leaf) }).Count) { continue }
        [pscustomobject]@{ Response = $response; Path = $path }
    }
    $watch.Stop()
    [pscustomobject]@{ Match = @($matches | Sort-Object { $_.Response.completedAtUtc } -Descending | Select-Object -First 1); LookupMs = [int]$watch.ElapsedMilliseconds }
}

function Get-AgentContextOutputPaths {
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)][string]$Root)
    $paths = @()
    foreach ($output in @($Response.outputPaths)) {
        $pathText = [string]$output
        [void](Get-AgentContextSafeResultPath -Path $pathText -Root $Root)
        $paths += $pathText
    }
    $paths
}

function Get-AgentContextResultSizes {
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)][string]$Root)
    $sizes = @()
    foreach ($path in @(Get-AgentContextOutputPaths -Response $Response -Root $Root)) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $item = Get-Item -LiteralPath $path
            $sizes += [pscustomobject]@{ path = $path; byteSize = [int64]$item.Length }
        }
    }
    $sizes
}

function New-AgentContextSummary {
    param(
        [Parameter(Mandatory = $true)]$Response,
        [Parameter(Mandatory = $true)][string]$ResponsePath,
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Operation,
        [string]$Provenance = 'live',
        [bool]$RuntimeFresh = $true,
        [int]$StatusTokenAgeSeconds = -1,
        $StatusBarrier = $null,
        [hashtable]$TimingOverrides = @{},
        $StatusDetails = $null,
        [string]$StaleNote = ''
    )
    $timings = [ordered]@{
        rootResolutionMs = 0
        readinessCheckMs = 0
        statusBarrierMs = 0
        requestWriteMs = 0
        requestQueueDelayMs = 0
        unityExecutionMs = 0
        responseWaitMs = 0
        responseParseMs = 0
        cacheLookupMs = 0
        resultHandlingMs = 0
    }
    foreach ($key in $TimingOverrides.Keys) { $timings[$key] = [int]$TimingOverrides[$key] }
    $resultWatch = [Diagnostics.Stopwatch]::StartNew()
    $safeOutputs = @(Get-AgentContextOutputPaths -Response $Response -Root $Root)
    $resultSizes = @(Get-AgentContextResultSizes -Response $Response -Root $Root)
    $resultWatch.Stop()
    if (-not $TimingOverrides.ContainsKey('resultHandlingMs')) { $timings.resultHandlingMs = [int]$resultWatch.ElapsedMilliseconds }
    $kind = $Provenance
    if ($kind -ne 'live' -and $kind -ne 'cached' -and $kind -ne 'staleCached') { $kind = 'live' }
    $warnings = @($Response.warnings)
    if ($StaleNote) { $warnings += $StaleNote }
    $summary = [ordered]@{
        clientSummaryVersion = $script:ClientSummaryVersion
        operation = $Operation
        requestId = if ($null -eq $Response.request) { '' } else { $Response.request.requestId }
        request = $Response.request
        success = [bool]$Response.success
        errorCategory = if ($null -eq $Response.error) { '' } else { [string]$Response.error.code }
        responsePath = $ResponsePath
        projectPath = $Response.projectPath
        editorSessionId = $Response.editorSessionId
        editorProcessId = $Response.editorProcessId
        unityVersion = $Response.unityVersion
        activeScenePath = $Response.activeScenePath
        activeSceneIsDirty = if ($null -ne $Response.PSObject.Properties['activeSceneIsDirty']) { $Response.activeSceneIsDirty } elseif ($null -ne $StatusDetails) { $StatusDetails.activeSceneIsDirty } else { $null }
        outputPaths = $safeOutputs
        resultSizes = $resultSizes
        outputs = $Response.outputs
        counts = $Response.counts
        warnings = $warnings
        error = $Response.error
        provenance = $kind
        runtimeFresh = $RuntimeFresh
        statusTokenAgeSeconds = $StatusTokenAgeSeconds
        statusBarrier = $StatusBarrier
        requestedProjections = $Response.requestedProjections
        completedProjections = $Response.completedProjections
        partialProjections = $Response.partialProjections
        projectionWarnings = $Response.projectionWarnings
        contentIdentities = $Response.contentIdentities
        sharedFromRequestId = $Response.sharedFromRequestId
        timings = $timings
    }
    [pscustomobject]$summary
}

Export-ModuleMember -Function @(
    'Get-AgentContextBridgeDiagnostics',
    'ConvertTo-AgentContextNormalizedPath',
    'New-AgentContextClientException',
    'Throw-AgentContextClientError',
    'Read-AgentContextJsonObject',
    'Read-AgentContextJsonFile',
    'Resolve-AgentContextProjectRoot',
    'Assert-AgentContextFieldSelection',
    'Get-AgentContextDirectories',
    'Assert-AgentContextExporterReady',
    'Get-AgentContextBundledExporterVersion',
    'Assert-AgentContextResponseIdentity',
    'Assert-AgentContextStatusIdentity',
    'New-AgentContextRequestId',
    'Write-AgentContextAtomicJson',
    'Get-AgentContextSafeResultPath',
    'Invoke-AgentContextLiveEnvelope',
    'Assert-AgentContextCapabilityRecord',
    'Get-AgentContextStatusTokenPayload',
    'Assert-AgentContextStatusTokenFresh',
    'Find-AgentContextCachedResponse',
    'Get-AgentContextOutputPaths',
    'Get-AgentContextResultSizes',
    'New-AgentContextSummary'
)
