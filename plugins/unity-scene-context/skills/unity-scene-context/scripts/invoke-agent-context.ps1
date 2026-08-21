<##
.SYNOPSIS
Submits a bounded Unity Scene Context query.

.PARAMETER QueryJsonPath
Path to a UTF-8 JSON object containing the operation-specific query. Prefer
this for values with spaces, quotes, arrays, or nested objects.

.PARAMETER QueryJson
Inline JSON query object. Use QueryJsonPath when nested PowerShell/native
argument forwarding could alter quoting.

.PARAMETER UnityProjectRoot
The Unity project root: the folder that directly contains Assets, Packages,
and ProjectSettings. In Unity Hub, use the project's context menu and choose
"Show in Explorer", then copy the path of the highlighted folder—not the
breadcrumb path, which commonly names only the containing folder.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Operation,

    [string]$UnityProjectRoot,

    [switch]$AllowLegacyProjectRoot,

    [string]$StartPath = (Get-Location).Path,

    [string]$QueryJson = '{}',

    [string]$QueryJsonPath,

    [string]$LimitsJson = '{}',

    [string]$LimitsJsonPath,

    [int]$TimeoutSeconds = 60,

    [string]$StatusToken,

    [switch]$SkipStatusBarrier,

    [ValidateRange(1, 300)]
    [int]$StatusFreshnessSeconds = 30,

    [string]$TargetJson,

    [string]$TargetJsonPath,

    [ValidateRange(1, 2147483647)]
    [int]$MaxResults,

    [ValidateRange(1, 2147483647)]
    [int]$MaxSerializedNodes,

    [ValidateRange(1, 2147483647)]
    [int]$MaxArrayElements,

    [ValidateRange(1, 2147483647)]
    [int]$MaxNestingDepth,

    [ValidateRange(1, 2147483647)]
    [int]$MaxStringLength,

    [ValidateRange(1, 2147483647)]
    [int]$MaxHierarchyDepth,

    [switch]$AllowCached,

    [switch]$PruneArtifacts,

    [switch]$PruneDryRun,

    [int]$RetentionDays = 30,

    [int]$MaxRequestGroups = 200
)

$ErrorActionPreference = 'Stop'
$requiredSchemaVersion = '3.0'
if ($QueryJsonPath -and $PSBoundParameters.ContainsKey('QueryJson')) { throw 'QueryJson and QueryJsonPath are mutually exclusive.' }
if ($LimitsJsonPath -and $PSBoundParameters.ContainsKey('LimitsJson')) { throw 'LimitsJson and LimitsJsonPath are mutually exclusive.' }
if ($TargetJsonPath -and $PSBoundParameters.ContainsKey('TargetJson')) { throw 'TargetJson and TargetJsonPath are mutually exclusive.' }
if ($SkipStatusBarrier -and $PSBoundParameters.ContainsKey('StatusToken')) { throw 'StatusToken and SkipStatusBarrier are mutually exclusive.' }
if (($PruneArtifacts -or $PruneDryRun) -and $Operation -ne 'maintainArtifacts') { throw '-PruneArtifacts and -PruneDryRun require -Operation maintainArtifacts.' }
if ($Operation -eq 'maintainArtifacts' -and -not $PruneArtifacts) { throw 'Artifact maintenance deletes nothing unless -PruneArtifacts is explicitly set.' }
if ($Operation -eq 'maintainArtifacts' -and $AllowCached) { throw 'Artifact maintenance requires a live exporter and cannot use -AllowCached.' }

$typedLimitNames = @('MaxResults', 'MaxSerializedNodes', 'MaxArrayElements', 'MaxNestingDepth', 'MaxStringLength', 'MaxHierarchyDepth')
$typedLimitsRequested = @($typedLimitNames | Where-Object { $PSBoundParameters.ContainsKey($_) })
if ($typedLimitsRequested.Count -gt 0 -and ($LimitsJsonPath -or $PSBoundParameters.ContainsKey('LimitsJson'))) {
    throw 'Typed limit parameters cannot be combined with LimitsJson or LimitsJsonPath.'
}

function ConvertTo-NormalizedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Read-JsonObject {
    param([Parameter(Mandatory = $true)][string]$Json, [Parameter(Mandatory = $true)][string]$Name)
    try { return ($Json | ConvertFrom-Json) }
    catch { throw "$Name must be valid JSON: $($_.Exception.Message)" }
}

function Add-TargetIdentityToQuery {
    param([Parameter(Mandatory = $true)]$Query, [Parameter(Mandatory = $true)]$Target)
    $identityNames = @('scenePath', 'globalObjectId', 'indexedPath', 'objectPath', 'objectName')
    foreach ($name in $identityNames) {
        $targetProperty = $Target.PSObject.Properties[$name]
        if ($null -eq $targetProperty -or [string]::IsNullOrWhiteSpace([string]$targetProperty.Value)) { continue }
        $queryProperty = $Query.PSObject.Properties[$name]
        if ($null -ne $queryProperty -and -not [string]::IsNullOrWhiteSpace([string]$queryProperty.Value) -and [string]$queryProperty.Value -ne [string]$targetProperty.Value) {
            throw "TargetJson conflicts with QueryJson.$name."
        }
        if ($null -eq $queryProperty) {
            $Query | Add-Member -NotePropertyName $name -NotePropertyValue $targetProperty.Value
        }
    }

    $handleProperty = $Target.PSObject.Properties['handle']
    if ($null -ne $handleProperty -and $Query.PSObject.Properties['indexedPath'] -eq $null -and -not [string]::IsNullOrWhiteSpace([string]$handleProperty.Value)) {
        $Query | Add-Member -NotePropertyName 'indexedPath' -NotePropertyValue ([string]$handleProperty.Value)
    }
    return $Query
}

function Get-ContextDirectories {
    param([Parameter(Mandatory = $true)][string]$Root)
    $context = Join-Path $Root 'Library\AgentContext'
    foreach ($name in @('Requests', 'Responses', 'Results')) {
        New-Item -ItemType Directory -Path (Join-Path $context $name) -Force | Out-Null
    }
    return [pscustomobject]@{
        Root = $context
        Requests = Join-Path $context 'Requests'
        Responses = Join-Path $context 'Responses'
        Results = Join-Path $context 'Results'
    }
}

function Get-SafeResultPath {
    param([Parameter(Mandatory=$true)][string]$Path, [Parameter(Mandatory=$true)][string]$Root)
    if (-not [IO.Path]::IsPathRooted($Path)) { throw "Exporter returned a non-absolute output path: $Path" }
    $full = [IO.Path]::GetFullPath($Path); $base = ([IO.Path]::GetFullPath((Join-Path $Root 'Library\AgentContext\Results'))).TrimEnd('\','/') + '\'
    if (-not $full.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)) { throw "Exporter returned an output outside Library/AgentContext/Results: $Path" }
    $full
}

function Assert-ExporterReady {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Directories)
    $sourceDirectory = Join-Path $Root 'Assets\Editor\AgentContext'
    foreach ($source in @('AgentSceneSnapshotExporter.cs', 'AgentSceneSnapshotExporter.Discovery.cs', 'AgentSceneSnapshotExporter.Artifacts.cs', 'AgentContextProjectionProvider.cs')) {
        if (-not (Test-Path -LiteralPath (Join-Path $sourceDirectory $source) -PathType Leaf)) {
            throw "exporter_not_ready: Unity exporter source is missing: $(Join-Path $sourceDirectory $source)"
        }
    }

    $readyPath = Join-Path $Directories.Root 'exporter-ready.json'
    if (-not (Test-Path -LiteralPath $readyPath -PathType Leaf)) {
        throw "exporter_not_ready: Exporter readiness is missing. Keep Unity open and focus the Editor until exporter-ready.json appears."
    }
    $ready = Get-Content -Raw -LiteralPath $readyPath | ConvertFrom-Json
    if ((ConvertTo-NormalizedPath $ready.projectPath) -ne (ConvertTo-NormalizedPath $Root)) {
        throw "Exporter readiness belongs to a different project: $($ready.projectPath)"
    }
    if ($ready.schemaVersion -ne $requiredSchemaVersion) {
        throw "Exporter schema mismatch; this client requires $requiredSchemaVersion but found $($ready.schemaVersion). Pull the repository and run install-project.ps1 -Force, then let Unity compile."
    }
    try { Get-Process -Id ([int]$ready.editorProcessId) -ErrorAction Stop | Out-Null }
    catch { throw "editor_unavailable: The Editor process from exporter-ready.json is not running; cached data may be used only with -AllowCached." }
    return $ready
}

function New-RequestId {
    return ('agent-{0}-{1}' -f (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss'), ([Guid]::NewGuid().ToString('N').Substring(0, 10)))
}

function Write-AtomicJson {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Value)
    $temporary = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    $Value | ConvertTo-Json -Depth 20 -Compress | Set-Content -LiteralPath $temporary -Encoding UTF8 -NoNewline
    Move-Item -LiteralPath $temporary -Destination $Path
}

function Wait-Response {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][int]$Seconds)
    $deadline = (Get-Date).ToUniversalTime().AddSeconds($Seconds)
    while ((Get-Date).ToUniversalTime() -lt $deadline) {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            try { return (Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json) }
            catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    throw "Timed out waiting for Unity response: $Path"
}

function Invoke-LiveEnvelope {
    param(
        [Parameter(Mandatory = $true)]$Directories,
        [Parameter(Mandatory = $true)]$Envelope,
        [Parameter(Mandatory = $true)][int]$Seconds
    )
    $requestPath = Join-Path $Directories.Requests ($Envelope.requestId + '.request.json')
    $responsePath = Join-Path $Directories.Responses ($Envelope.requestId + '.response.json')
    Write-AtomicJson -Path $requestPath -Value $Envelope
    return Wait-Response -Path $responsePath -Seconds $Seconds
}

function Assert-CapabilityRecord {
    param([Parameter(Mandatory = $true)]$StatusDetails, [Parameter(Mandatory = $true)][string]$RequestedOperation)
    if ($null -eq $StatusDetails.capabilities -or $requiredSchemaVersion -notin @($StatusDetails.capabilities.supportedRequestSchemas)) {
        throw "Exporter capabilities are schema-incompatible. Pull the repository and run install-project.ps1 -Force, then let Unity compile."
    }
    if ($RequestedOperation -notin @($StatusDetails.capabilities.operations)) {
        throw "The live exporter does not advertise operation '$RequestedOperation'. Reinstall/update the project exporter."
    }
}

function Test-JsonSubset {
    param($Wanted, $Actual)
    if ($null -eq $Wanted) { return $true }
    if ($Wanted -is [System.Array]) {
        return (($Wanted | ConvertTo-Json -Depth 20 -Compress) -eq ($Actual | ConvertTo-Json -Depth 20 -Compress))
    }
    if ($Wanted -is [pscustomobject]) {
        foreach ($property in $Wanted.PSObject.Properties) {
            if ($null -eq $Actual -or $null -eq $Actual.PSObject.Properties[$property.Name]) { return $false }
            if (-not (Test-JsonSubset $property.Value $Actual.PSObject.Properties[$property.Name].Value)) { return $false }
        }
        return $true
    }
    return [string]$Wanted -eq [string]$Actual
}

function Find-CachedResponse {
    param([Parameter(Mandatory = $true)][string]$ResponsesDirectory, [Parameter(Mandatory = $true)][string]$Project, [Parameter(Mandatory = $true)]$Envelope)
    $manifestPath = Join-Path (Split-Path -Parent $ResponsesDirectory) 'artifact-manifest.json'
    $candidatePaths = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        try {
            $manifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
            foreach ($entry in @($manifest.entries | Sort-Object completedAtUtc -Descending)) {
                if ($entry.status -ne 'completed' -or -not $entry.success -or [string]::IsNullOrWhiteSpace([string]$entry.responsePath)) { continue }
                if (Test-Path -LiteralPath $entry.responsePath -PathType Leaf) { [void]$candidatePaths.Add([string]$entry.responsePath) }
            }
        }
        catch { }
    }
    foreach ($path in @(Get-ChildItem -LiteralPath $ResponsesDirectory -Filter '*.response.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)) {
        if ($candidatePaths -notcontains $path.FullName) { [void]$candidatePaths.Add($path.FullName) }
    }
    $matches = foreach ($path in $candidatePaths) {
        try { $response = Get-Content -Raw -LiteralPath ([string]$path) | ConvertFrom-Json } catch { continue }
        if (-not $response.success -or (ConvertTo-NormalizedPath $response.projectPath) -ne (ConvertTo-NormalizedPath $Project)) { continue }
        if ($null -eq $response.request -or $response.request.operation -ne $Envelope.operation) { continue }
        if (-not (Test-JsonSubset $Envelope.query $response.request.query)) { continue }
        if (-not (Test-JsonSubset $Envelope.limits $response.request.limits)) { continue }
        [pscustomobject]@{ Response = $response; Path = [string]$path }
    }
    return @($matches | Sort-Object { $_.Response.completedAtUtc } -Descending | Select-Object -First 1)
}

function New-Summary {
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)][string]$ResponsePath, [Parameter(Mandatory = $true)]$Freshness, $StatusBarrier = $null, [string]$StatusToken = '')
    $safeOutputs = @()
    foreach ($output in @($Response.outputPaths)) { $safeOutputs += Get-SafeResultPath ([string]$output) ([string]$Response.projectPath) }
    $operation = if ($null -eq $Response.request) { '' } else { [string]$Response.request.operation }
    $kind = if ($Freshness.kind -in @('live', 'cached', 'staleCached')) { [string]$Freshness.kind } else { 'live' }
    $tokenAge = -1
    if ($null -ne $StatusBarrier -and $null -ne $StatusBarrier.PSObject.Properties['ageSeconds']) { $tokenAge = [int]$StatusBarrier.ageSeconds }
    elseif ($kind -eq 'live' -and -not [string]::IsNullOrWhiteSpace($StatusToken)) { $tokenAge = 0 }
    $queueDelayMs = 0
    $unityExecutionMs = 0
    try {
        $requested = [DateTime]::Parse([string]$Response.requestedAtUtc).ToUniversalTime()
        $started = [DateTime]::Parse([string]$Response.startedAtUtc).ToUniversalTime()
        $completed = [DateTime]::Parse([string]$Response.completedAtUtc).ToUniversalTime()
        $queueDelayMs = [Math]::Max(0, [int]($started - $requested).TotalMilliseconds)
        $unityExecutionMs = [Math]::Max(0, [int]($completed - $started).TotalMilliseconds)
    } catch { }
    $resultSizes = @()
    foreach ($output in $safeOutputs) { if (Test-Path -LiteralPath $output -PathType Leaf) { $resultSizes += [pscustomobject]@{ path = $output; byteSize = [int64](Get-Item -LiteralPath $output).Length } } }
    return [pscustomobject]@{
         clientSummaryVersion = '1'
         operation = $operation
         requestId = if ($null -eq $Response.request) { '' } else { $Response.request.requestId }
         request = $Response.request
         success = $Response.success
         errorCategory = if ($null -eq $Response.error) { '' } else { [string]$Response.error.code }
         responsePath = $ResponsePath
         projectPath = $Response.projectPath
         editorSessionId = $Response.editorSessionId
         editorProcessId = $Response.editorProcessId
         unityVersion = $Response.unityVersion
         activeScenePath = $Response.activeScenePath
         activeSceneIsDirty = if ($null -ne $Response.PSObject.Properties['activeSceneIsDirty']) { $Response.activeSceneIsDirty } else { $null }
         outputPaths = $safeOutputs
         resultSizes = $resultSizes
         outputs = $Response.outputs
        counts = $Response.counts
         warnings = $Response.warnings
         error = $Response.error
         contentIdentities = $Response.contentIdentities
         sharedFromRequestId = $Response.sharedFromRequestId
         requestedProjections = $Response.requestedProjections
         completedProjections = $Response.completedProjections
         partialProjections = $Response.partialProjections
         projectionWarnings = $Response.projectionWarnings
         freshness = $Freshness
         provenance = $kind
         runtimeFresh = [bool]$Freshness.runtimeFresh
         statusTokenAgeSeconds = $tokenAge
         statusBarrier = $StatusBarrier
         statusToken = $StatusToken
         timings = [ordered]@{ rootResolutionMs = 0; readinessCheckMs = 0; statusBarrierMs = 0; requestQueueDelayMs = $queueDelayMs; unityExecutionMs = $unityExecutionMs; responseWaitMs = 0; responseParseMs = 0; cacheLookupMs = 0; resultHandlingMs = 0 }
     }
}

function Get-StatusTokenPayload {
    param([Parameter(Mandatory = $true)][string]$Token)
    try {
        $bytes = [Convert]::FromBase64String($Token)
        return ([Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json)
    }
    catch {
         throw 'status_token_invalid: StatusToken is malformed; request a fresh editorStatus token.'
    }
}

function Assert-StatusTokenFresh {
    param([Parameter(Mandatory = $true)][string]$Token, [Parameter(Mandatory = $true)]$Ready, [Parameter(Mandatory = $true)][string]$RequestedOperation, [Parameter(Mandatory = $true)][int]$FreshnessSeconds)
    $payload = Get-StatusTokenPayload -Token $Token
    if ($payload.schemaVersion -ne $requiredSchemaVersion -or $payload.sessionId -ne $Ready.editorSessionId -or [int]$payload.editorProcessId -ne [int]$Ready.editorProcessId) {
        throw 'status_token_session_mismatch: StatusToken belongs to a different exporter session or schema; request a fresh editorStatus token.'
    }
    try { $captured = [DateTime]::Parse([string]$payload.capturedAtUtc).ToUniversalTime() }
    catch { throw 'status_token_invalid: StatusToken has an invalid timestamp; request a fresh editorStatus token.' }
    $age = ((Get-Date).ToUniversalTime() - $captured).TotalSeconds
    if ($age -lt -5 -or $age -gt $FreshnessSeconds) {
        throw "status_token_expired: StatusToken is older than the $FreshnessSeconds-second freshness window; request a fresh editorStatus token."
    }
    if ($RequestedOperation -notin @($payload.operations)) {
        throw "status_token_operation_mismatch: The status token does not advertise operation '$RequestedOperation'; request a fresh editorStatus token after updating the exporter."
    }
    return [pscustomobject]@{ kind = 'token'; runtimeFresh = $true; capturedAtUtc = $payload.capturedAtUtc; ageSeconds = [Math]::Max(0, [int]$age); editorSessionId = $payload.sessionId }
}

$resolver = Join-Path $PSScriptRoot 'resolve-unity-project-root.ps1'
if (-not (Test-Path -LiteralPath $resolver -PathType Leaf)) { throw "Unity root resolver is missing: $resolver" }
$resolverArguments = @('-StartPath', $StartPath)
if (-not [string]::IsNullOrWhiteSpace($UnityProjectRoot)) { $resolverArguments = @('-UnityProjectRoot', $UnityProjectRoot) + $resolverArguments }
if ($AllowLegacyProjectRoot) { $resolverArguments += '-AllowLegacyProjectRoot' }
$rootOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $resolver @resolverArguments
if ($LASTEXITCODE -ne 0) { throw "Unity project root resolution failed." }
$root = [string]($rootOutput | Select-Object -Last 1)
if ([string]::IsNullOrWhiteSpace($root)) { throw 'Unity project root resolution returned no path.' }
$queryInput = if ($QueryJsonPath) { if (-not (Test-Path -LiteralPath $QueryJsonPath -PathType Leaf)) { throw "QueryJsonPath does not exist: $QueryJsonPath" }; Get-Content -Raw -LiteralPath $QueryJsonPath } else { $QueryJson }
$query = Read-JsonObject -Json $queryInput -Name 'QueryJson'
if ($TargetJsonPath) {
    if (-not (Test-Path -LiteralPath $TargetJsonPath -PathType Leaf)) { throw "TargetJsonPath does not exist: $TargetJsonPath" }
    $target = Read-JsonObject -Json (Get-Content -Raw -LiteralPath $TargetJsonPath) -Name 'TargetJson'
    Add-TargetIdentityToQuery -Query $query -Target $target | Out-Null
}
elseif ($TargetJson) {
    $target = Read-JsonObject -Json $TargetJson -Name 'TargetJson'
    Add-TargetIdentityToQuery -Query $query -Target $target | Out-Null
}

if ($typedLimitsRequested.Count -gt 0) {
    $limits = [ordered]@{}
    $typedLimitMap = [ordered]@{
        MaxResults = 'maxResults'
        MaxSerializedNodes = 'maxSerializedNodes'
        MaxArrayElements = 'maxArrayElements'
        MaxNestingDepth = 'maxNestingDepth'
        MaxStringLength = 'maxStringLength'
        MaxHierarchyDepth = 'maxHierarchyDepth'
    }
    foreach ($name in $typedLimitNames) {
        if ($PSBoundParameters.ContainsKey($name)) { $limits[$typedLimitMap[$name]] = [int]$PSBoundParameters[$name] }
    }
}
else {
    $limitsInput = if ($LimitsJsonPath) { if (-not (Test-Path -LiteralPath $LimitsJsonPath -PathType Leaf)) { throw "LimitsJsonPath does not exist: $LimitsJsonPath" }; Get-Content -Raw -LiteralPath $LimitsJsonPath } else { $LimitsJson }
    $limits = Read-JsonObject -Json $limitsInput -Name 'LimitsJson'
}
$directories = Get-ContextDirectories -Root $root
$envelope = [ordered]@{
    schemaVersion = $requiredSchemaVersion
    requestId = New-RequestId
    operation = $Operation
    query = $query
    limits = $limits
    maintenance = [ordered]@{
        prune = [bool]$PruneArtifacts
        dryRun = [bool]$PruneDryRun
        retentionDays = $RetentionDays
        maxRequestGroups = $MaxRequestGroups
    }
}

$ready = $null
$statusBarrier = $null
$statusTokenForSummary = ''
try {
    $ready = Assert-ExporterReady -Root $root -Directories $directories
}
catch {
    if (-not $AllowCached) { throw }
    $cached = Find-CachedResponse -ResponsesDirectory $directories.Responses -Project $root -Envelope $envelope
    if ($cached.Count -eq 0) { throw "Unity is unavailable and no matching cached response exists for operation '$Operation'." }
    $cachedResponse = $cached[0].Response
    $exported = [DateTime]::Parse($cachedResponse.completedAtUtc).ToUniversalTime()
    $freshness = [pscustomobject]@{
        kind = 'staleCached'
        runtimeFresh = $false
        projectPath = $root
        editorSessionId = $cachedResponse.editorSessionId
        exportedAtUtc = $cachedResponse.completedAtUtc
        ageSeconds = [int]((Get-Date).ToUniversalTime().Subtract($exported).TotalSeconds)
        note = 'Offline cache fallback is unverifiable and is never runtime-fresh.'
    }
    New-Summary -Response $cachedResponse -ResponsePath $cached.Path -Freshness $freshness
    return
}

if ($Operation -ne 'editorStatus') {
    if ($SkipStatusBarrier) {
        $statusBarrier = [pscustomobject]@{ kind = 'skipped'; runtimeFresh = $false; note = 'The caller explicitly skipped status negotiation; Editor idle/play-mode state was not rechecked.' }
    }
    elseif ($StatusToken) {
        $statusBarrier = Assert-StatusTokenFresh -Token $StatusToken -Ready $ready -RequestedOperation $Operation -FreshnessSeconds $StatusFreshnessSeconds
        $statusTokenForSummary = $StatusToken
    }
    else {
        $statusEnvelope = [ordered]@{
            schemaVersion = $requiredSchemaVersion
            requestId = New-RequestId
            operation = 'editorStatus'
            query = [pscustomobject]@{}
            limits = [pscustomobject]@{}
        }
        $status = Invoke-LiveEnvelope -Directories $directories -Envelope $statusEnvelope -Seconds $TimeoutSeconds
        if (-not $status.success) {
            $statusCode = if ($null -eq $status.error -or [string]::IsNullOrWhiteSpace([string]$status.error.code)) { 'editor_unavailable' } else { [string]$status.error.code }
            $statusMessage = if ($null -eq $status.error) { 'editorStatus failed without an error payload.' } else { [string]$status.error.message }
            throw "${statusCode}: $statusMessage"
        }
    $statusOutput = $status.outputPaths | Where-Object { $_ -like '*editor-status.json' } | Select-Object -First 1
    if (-not $statusOutput) { throw 'The status barrier response did not provide an editor-status output.' }
    $statusOutput = Get-SafeResultPath $statusOutput $root
        $statusDetails = Get-Content -Raw -LiteralPath $statusOutput | ConvertFrom-Json
        Assert-CapabilityRecord -StatusDetails $statusDetails -RequestedOperation $Operation
        if ($statusDetails.isCompiling -or $statusDetails.isUpdating -or $statusDetails.isPlaying) {
            throw 'editor_not_idle: Unity Editor is not idle; wait for compilation/update/play mode to finish and retry.'
        }
        $statusTokenForSummary = [string]$statusDetails.statusToken
        if ([string]::IsNullOrWhiteSpace($statusTokenForSummary)) { throw 'The editorStatus output did not provide a statusToken.' }
        $statusBarrier = [pscustomobject]@{ kind = 'fresh'; runtimeFresh = $true; capturedAtUtc = $statusDetails.capturedAtUtc; editorSessionId = $statusDetails.editorSessionId; note = 'Fresh editorStatus capability and idle-state negotiation completed.' }
    }
}

$response = Invoke-LiveEnvelope -Directories $directories -Envelope $envelope -Seconds $TimeoutSeconds
$responsePath = Join-Path $directories.Responses ($envelope.requestId + '.response.json')
if (-not $response.success) {
    New-Summary -Response $response -ResponsePath $responsePath -Freshness ([pscustomobject]@{ kind = if ($response.provenance -eq 'cached') { 'cached' } else { 'live' }; runtimeFresh = $null -eq $statusBarrier -or [bool]$statusBarrier.runtimeFresh; projectPath = $root; editorSessionId = $response.editorSessionId; exportedAtUtc = $response.completedAtUtc }) -StatusBarrier $statusBarrier -StatusToken $statusTokenForSummary
    $errorCode = if ($null -eq $response.error -or [string]::IsNullOrWhiteSpace([string]$response.error.code)) { 'export_failed' } else { [string]$response.error.code }
    $errorMessage = if ($null -eq $response.error) { 'Unity request failed without an error payload.' } else { [string]$response.error.message }
    throw "${errorCode}: $errorMessage"
}

if ($Operation -eq 'editorStatus') {
    $statusOutput = $response.outputPaths | Where-Object { $_ -like '*editor-status.json' } | Select-Object -First 1
    if (-not $statusOutput) { throw 'The editorStatus response did not provide an editor-status output.' }
    $statusOutput = Get-SafeResultPath $statusOutput $root
    $statusDetails = Get-Content -Raw -LiteralPath $statusOutput | ConvertFrom-Json
    Assert-CapabilityRecord -StatusDetails $statusDetails -RequestedOperation $Operation
    if ($statusDetails.isCompiling -or $statusDetails.isUpdating -or $statusDetails.isPlaying) {
        throw 'Unity Editor is not idle; wait for compilation/update/play mode to finish and retry.'
    }
    $statusTokenForSummary = [string]$statusDetails.statusToken
    $statusBarrier = [pscustomobject]@{ kind = 'fresh'; runtimeFresh = $true; capturedAtUtc = $statusDetails.capturedAtUtc; editorSessionId = $statusDetails.editorSessionId; note = 'Fresh editorStatus capability and idle-state negotiation completed.' }
}

$freshness = [pscustomobject]@{
    kind = if ($response.provenance -eq 'cached') { 'cached' } else { 'live' }
    runtimeFresh = $null -eq $statusBarrier -or [bool]$statusBarrier.runtimeFresh
    projectPath = $root
    editorSessionId = $response.editorSessionId
    exportedAtUtc = $response.completedAtUtc
}
New-Summary -Response $response -ResponsePath $responsePath -Freshness $freshness -StatusBarrier $statusBarrier -StatusToken $statusTokenForSummary
