#requires -Version 7.6
#requires -PSEdition Core
<##
.SYNOPSIS
Runs several related read-only Unity Scene Context queries in one PowerShell
process with one editorStatus barrier and automatic status-token handling.

.DESCRIPTION
Pass a UTF-8 JSON array (or an object with a `queries` array) through
QueriesJsonPath. Each entry contains operation, query/queryFile, target/
targetFile, limits/limitsFile, and an optional timeoutSeconds. The wrapper
resolves the project once, negotiates one fresh editorStatus token, and sends
the read-only requests directly from this process.
#>
[CmdletBinding()]
param(
    [string]$UnityProjectRoot,
    [string]$StartPath = (Get-Location).Path,
    [string]$QueriesJson,
    [string]$QueriesJsonPath,
    [ValidateRange(1, 32)][int]$MaxOperations = 12,
    [ValidateRange(1, 600)][int]$TimeoutSeconds = 60,
    [ValidateRange(1, 300)][int]$StatusFreshnessSeconds = 30,
    [string]$UnityCliPath,
    [switch]$DisableCliRecovery,
    [ValidateRange(1,60)][int]$CliRecoveryTimeoutSeconds = 30,
    [switch]$FinalStatusCheck,
    [switch]$AllowCached,
    [switch]$KeepArtifacts,
    [switch]$BatchInspectorQueries,
    [switch]$SkipStatusBarrier,
    [switch]$AllowLegacyProjectRoot
)

Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -Force -DisableNameChecking
if ($QueriesJsonPath -and $PSBoundParameters.ContainsKey('QueriesJson')) { throw 'QueriesJson and QueriesJsonPath are mutually exclusive.' }
if (-not $QueriesJsonPath -and -not $PSBoundParameters.ContainsKey('QueriesJson')) { throw 'Provide QueriesJsonPath or QueriesJson.' }

$modulePath = Join-Path $PSScriptRoot 'agent-context-client.psm1'
if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) { throw "Shared Scene Context client module is missing: $modulePath" }
Import-Module -Name $modulePath -Force -DisableNameChecking

function Get-SessionProperty {
    param($Object, [Parameter(Mandatory = $true)][string[]]$Names)
    if ($null -eq $Object) { return $null }
    foreach ($name in $Names) {
        $property = $Object.PSObject.Properties[$name]
        if ($null -ne $property) { return $property.Value }
    }
    return $null
}

function Read-SessionValue {
    param($Entry, [Parameter(Mandatory = $true)][string[]]$InlineNames, [Parameter(Mandatory = $true)][string[]]$FileNames, [Parameter(Mandatory = $true)][string]$Name)
    $file = Get-SessionProperty -Object $Entry -Names $FileNames
    $inline = Get-SessionProperty -Object $Entry -Names $InlineNames
    if ($file -and $null -ne $inline) { throw "$Name and its file form are mutually exclusive." }
    if ($file) { return (Read-AgentContextJsonFile -Path ([string]$file) -Name $Name) }
    if ($null -eq $inline) { return (Read-AgentContextJsonObject -Json '{}' -Name $Name) }
    if ($inline -is [string]) { return (Read-AgentContextJsonObject -Json ([string]$inline) -Name $Name) }
    return $inline
}

function Add-SessionTargetIdentityToQuery {
    param([Parameter(Mandatory = $true)]$Query, [Parameter(Mandatory = $true)]$Target)
    $identityNames = @('scenePath', 'globalObjectId', 'indexedPath', 'objectPath', 'objectName')
    foreach ($name in $identityNames) {
        $targetProperty = $Target.PSObject.Properties[$name]
        if ($null -eq $targetProperty -or [string]::IsNullOrWhiteSpace([string]$targetProperty.Value)) { continue }
        $queryProperty = $Query.PSObject.Properties[$name]
        if ($null -ne $queryProperty -and -not [string]::IsNullOrWhiteSpace([string]$queryProperty.Value) -and [string]$queryProperty.Value -ne [string]$targetProperty.Value) {
            throw (New-AgentContextClientException -Category 'identity_conflict' -Message ("Target identity conflicts with query.{0}." -f $name))
        }
        if ($null -eq $queryProperty) { $Query | Add-Member -NotePropertyName $name -NotePropertyValue $targetProperty.Value }
    }
    $handle = $Target.PSObject.Properties['handle']
    if ($null -ne $handle -and $Query.PSObject.Properties['indexedPath'] -eq $null -and -not [string]::IsNullOrWhiteSpace([string]$handle.Value)) {
        $Query | Add-Member -NotePropertyName 'indexedPath' -NotePropertyValue ([string]$handle.Value)
    }
    return $Query
}

function ConvertTo-SessionEnvelope {
    param([Parameter(Mandatory = $true)]$Entry)
    $operation = [string](Get-SessionProperty -Object $Entry -Names @('operation'))
    if ([string]::IsNullOrWhiteSpace($operation)) { throw (New-AgentContextClientException -Category 'missing_operation' -Message 'Each session query entry requires operation.') }
    $query = Read-SessionValue -Entry $Entry -InlineNames @('query') -FileNames @('queryFile', 'queryPath', 'queryJsonPath') -Name 'query'
    if ($null -eq $query) { $query = [pscustomobject]@{} }
    Assert-AgentContextFieldSelection $query
    $targetFile = Get-SessionProperty -Object $Entry -Names @('targetFile', 'targetPath', 'targetJsonPath')
    $targetInline = Get-SessionProperty -Object $Entry -Names @('target')
    if ($targetFile -and $null -ne $targetInline) { throw 'target and its file form are mutually exclusive.' }
    if ($targetFile) { $target = Read-AgentContextJsonFile -Path ([string]$targetFile) -Name 'target' }
    elseif ($null -ne $targetInline) {
        if ($targetInline -is [string]) { $target = Read-AgentContextJsonObject -Json ([string]$targetInline) -Name 'target' }
        else { $target = $targetInline }
    }
    else { $target = $null }
    if ($null -ne $target) { Add-SessionTargetIdentityToQuery -Query $query -Target $target | Out-Null }
    $limits = Read-SessionValue -Entry $Entry -InlineNames @('limits') -FileNames @('limitsFile', 'limitsPath', 'limitsJsonPath') -Name 'limits'
    $timeout = Get-SessionProperty -Object $Entry -Names @('timeoutSeconds', 'timeout')
    if ($null -eq $timeout) { $timeout = $TimeoutSeconds }
    $timeout = [int]$timeout
    if ($timeout -lt 1 -or $timeout -gt 600) { throw (New-AgentContextClientException -Category 'invalid_timeout' -Message 'Each query timeoutSeconds must be between 1 and 600.') }
    [pscustomobject]@{
        operation = $operation
        query = $query
        limits = $limits
        timeoutSeconds = $timeout
        source = $Entry
    }
}

function Join-InspectorQueries {
    param([object[]]$Queries)
    # Only adjacent queries can be combined without changing execution order.
    $previous = $null
    $previousKey = $null
    $identityFields = 'globalObjectId','indexedPath','objectPath','objectName'
    foreach ($item in $Queries) {
        $key = $null
        if ($item.operation -ceq 'objectDetails' -and !$item.query.assetPath -and !$item.query.targets) {
            $identity = [ordered]@{}
            $common = [ordered]@{}
            foreach ($property in $item.query.PSObject.Properties) {
                if ($property.Name -in $identityFields) { $identity[$property.Name] = $property.Value }
                else { $common[$property.Name] = $property.Value }
            }
            if ($identity.Count) {
                $key = ConvertTo-Json -InputObject @($common,$item.limits,$item.timeoutSeconds) -Depth 32 -Compress
            }
        }
        if ($key -and $key -ceq $previousKey) {
            if ($previous.operation -eq 'objectDetails') {
                $previous.operation = 'batchObjectDetails'
                $common.targets = @($firstIdentity)
                $previous.query = [pscustomobject]$common
            }
            $previous.query.targets += [pscustomobject]$identity
            continue
        }
        if ($previous) { $previous }
        $previous = $item
        $previousKey = $key
        $firstIdentity = [pscustomobject]$identity
    }
    if ($previous) { $previous }
}

function New-SessionEnvelope {
    param([Parameter(Mandatory = $true)]$Query)
    [ordered]@{
        schemaVersion = '3.0'
        requestId = New-AgentContextRequestId
        operation = $Query.operation
        keepArtifacts = [bool]$KeepArtifacts
        query = $Query.query
        limits = $Query.limits
    }
}

function Get-SessionExceptionCategory {
    param([Parameter(Mandatory = $true)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $category = [string]$ErrorRecord.Exception.Data['category']
    if ([string]::IsNullOrWhiteSpace($category)) { $category = 'client_error' }
    $category
}

function New-SessionErrorSummary {
    param([Parameter(Mandatory = $true)]$Query, [Parameter(Mandatory = $true)][string]$Category, [Parameter(Mandatory = $true)][string]$Message, [string]$ProjectPath = '', [string]$EditorSessionId = '', [bool]$RuntimeFresh = $false, [string]$Provenance = 'live', [int]$StatusTokenAgeSeconds = -1, [hashtable]$Timings = @{})
    [pscustomobject][ordered]@{
        clientSummaryVersion = '1'
        operation = $Query.operation
        requestId = ''
        success = $false
        errorCategory = $Category
        responsePath = ''
        projectPath = $ProjectPath
        editorSessionId = $EditorSessionId
        editorProcessId = 0
        activeScenePath = ''
        activeSceneIsDirty = $null
        outputPaths = @()
        resultSizes = @()
        outputs = @()
        counts = $null
        warnings = @()
        error = [pscustomobject]@{ code = $Category; message = $Message; candidates = @() }
        provenance = $Provenance
        runtimeFresh = $RuntimeFresh
        statusTokenAgeSeconds = $StatusTokenAgeSeconds
        statusBarrier = $null
        requestedProjections = @()
        completedProjections = @()
        partialProjections = @()
        projectionWarnings = @()
        timings = $Timings
    }
}

function Invoke-SessionStatusBarrierCore {
    param([Parameter(Mandatory = $true)]$Directories, [Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][int]$Timeout)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $envelope = [ordered]@{ schemaVersion = '3.0'; requestId = New-AgentContextRequestId; operation = 'editorStatus'; query = [pscustomobject]@{}; limits = [pscustomobject]@{} }
    $live = Invoke-AgentContextLiveEnvelope -Directories $Directories -Envelope $envelope -Seconds $Timeout
    Assert-AgentContextResponseIdentity -Response $live.Response -Ready $ready -Root $Root -RequestId $envelope.requestId
    if (-not $live.Response.success) {
        $code = if ($null -eq $live.Response.error) { 'editor_unavailable' } else { [string]$live.Response.error.code }
        $message = if ($null -eq $live.Response.error) { 'editorStatus failed without an error payload.' } else { [string]$live.Response.error.message }
        Throw-AgentContextClientError -Category $code -Message $message
    }
    $statusPath = @($live.Response.outputPaths | Where-Object { [string]$_ -like '*editor-status.json' } | Select-Object -First 1)
    if ($statusPath.Count -eq 0) { Throw-AgentContextClientError -Category 'exporter_not_ready' -Message 'The status barrier response did not provide an editor-status output.' }
    $statusPath = Get-AgentContextSafeResultPath -Path ([string]$statusPath[0]) -Root $Root
    try { $details = Get-Content -Raw -LiteralPath $statusPath | ConvertFrom-Json }
    catch { Throw-AgentContextClientError -Category 'exporter_not_ready' -Message ("The editor-status output is malformed: {0}" -f $_.Exception.Message) }
    Assert-AgentContextStatusIdentity -Details $details -Ready $ready -Root $Root -FreshnessSeconds $StatusFreshnessSeconds
    Assert-AgentContextCapabilityRecord -StatusDetails $details -RequestedOperation 'editorStatus'
    if ($details.isCompiling -or $details.isUpdating -or $details.isPlaying) {
        if($details.isPlaying){Throw-AgentContextClientError -Category 'editor_playing' -Message 'Live context requires an idle Editor.'}
        Throw-AgentContextClientError -Category 'editor_not_idle' -Message 'Unity Editor is compiling or updating.'
    }
    $token = [string]$details.statusToken
    if ([string]::IsNullOrWhiteSpace($token)) { Throw-AgentContextClientError -Category 'exporter_not_ready' -Message 'The editorStatus output did not provide a statusToken.' }
    $watch.Stop()
    [pscustomobject]@{
        Live = $live
        Details = $details
        Token = $token
        Barrier = [pscustomobject]@{ kind = 'fresh'; runtimeFresh = $true; capturedAtUtc = $details.capturedAtUtc; editorSessionId = $details.editorSessionId; note = 'Fresh editorStatus capability and idle-state negotiation completed.' }
        Timings = [ordered]@{ statusBarrierMs = [int]$watch.ElapsedMilliseconds; requestWriteMs = $live.Timings.requestWriteMs; requestQueueDelayMs = $live.Timings.requestQueueDelayMs; unityExecutionMs = $live.Timings.unityExecutionMs; responseWaitMs = $live.Timings.responseWaitMs; responseParseMs = $live.Timings.responseParseMs }
    }
}

function Invoke-SessionStatusBarrier {
    param($Directories,[string]$Root,[int]$Timeout)
    try { Invoke-SessionStatusBarrierCore -Directories $Directories -Root $Root -Timeout $Timeout }
    catch {
        $original=$_
        $category=Get-SessionExceptionCategory -ErrorRecord $_
        if($DisableCliRecovery -or $SkipStatusBarrier -or 'maintainArtifacts' -in @($queries.operation) -or $recoveryUsed -or $category -notin @('response_timeout','editor_unavailable','editor_not_idle')){throw}
        $script:recoveryUsed=$true
        $script:cliRecovery=Invoke-SceneCliDiagnostics -Root $Root -UnityCliPath $UnityCliPath -TimeoutSeconds $CliRecoveryTimeoutSeconds -WaitUntilReady -ExpectedEditorProcessId ([int]$ready.editorProcessId)
        $script:cliOriginalFailure=$original.Exception.Message
        if($cliRecovery.errorCategory -eq 'editor_blocked_by_dialog'){
            throw (New-AgentContextClientException -Category 'editor_blocked_by_dialog' -Message (($cliRecovery.errors -join ' ')+' Original failure: '+$cliOriginalFailure) -Details $cliRecovery)
        }
        $script:ready=Assert-AgentContextExporterReady -Root $Root -Directories $Directories
        try { Invoke-SessionStatusBarrierCore -Directories $Directories -Root $Root -Timeout $Timeout }
        catch { $code=Get-SessionExceptionCategory -ErrorRecord $_;throw (New-AgentContextClientException -Category $code -Message ($_.Exception.Message+' Original failure: '+$original.Exception.Message+' CLI recovery: '+($cliRecovery | ConvertTo-Json -Depth 20 -Compress)) -Details $cliRecovery) }
    }
}

$rootWatch = [Diagnostics.Stopwatch]::StartNew()
$root = Resolve-AgentContextProjectRoot -UnityProjectRoot $UnityProjectRoot -StartPath $StartPath -AllowLegacyProjectRoot:$AllowLegacyProjectRoot
$rootWatch.Stop()
$directories = Get-AgentContextDirectories -Root $root

$queriesInput = if ($QueriesJsonPath) {
    if (-not (Test-Path -LiteralPath $QueriesJsonPath -PathType Leaf)) { throw "QueriesJsonPath does not exist: $QueriesJsonPath" }
    Get-Content -Raw -LiteralPath $QueriesJsonPath
} else { $QueriesJson }
$parsedQueries = Read-AgentContextJsonObject -Json $queriesInput -Name 'QueriesJson'
if ($null -ne $parsedQueries.PSObject.Properties['queries']) { $parsedQueries = $parsedQueries.queries }
$entries = @($parsedQueries)
if ($entries.Count -eq 0) { throw (New-AgentContextClientException -Category 'missing_queries' -Message 'The session must contain at least one query entry.') }
if ($entries.Count -gt $MaxOperations) { throw (New-AgentContextClientException -Category 'too_many_operations' -Message ("The session contains {0} operations; the maximum is {1}." -f $entries.Count, $MaxOperations)) }
$queries = @($entries | ForEach-Object { ConvertTo-SessionEnvelope -Entry $_ })
if ($BatchInspectorQueries) { $queries = @(Join-InspectorQueries $queries) }

$ready = $null
$readinessWatch = [Diagnostics.Stopwatch]::StartNew()
try { $ready = Assert-AgentContextExporterReady -Root $root -Directories $directories }
catch {
    $readinessWatch.Stop()
    if (-not $AllowCached) { throw }
    $offlineReason = $_.Exception.Message
}
$readinessWatch.Stop()
$baseTimings = [ordered]@{ rootResolutionMs = [int]$rootWatch.ElapsedMilliseconds; readinessCheckMs = [int]$readinessWatch.ElapsedMilliseconds }
$querySummaries = New-Object System.Collections.Generic.List[object]
$statusSummary = $null
$statusDetails = $null
$statusToken = ''
$statusBarrier = $null
$statusTiming = [ordered]@{}
$script:recoveryUsed = $false
$script:cliRecovery=$null
$script:cliOriginalFailure=$null
$offline = $null -eq $ready

if (-not $offline -and -not $SkipStatusBarrier) {
    try {
        $status = Invoke-SessionStatusBarrier -Directories $directories -Root $root -Timeout $TimeoutSeconds
        $statusDetails = $status.Details
        $statusToken = $status.Token
        $statusBarrier = $status.Barrier
        $statusTiming = $status.Timings
        $statusSummaryTimings = [ordered]@{}
        foreach ($key in $baseTimings.Keys) { $statusSummaryTimings[$key] = $baseTimings[$key] }
        foreach ($key in $statusTiming.Keys) { $statusSummaryTimings[$key] = $statusTiming[$key] }
        $statusSummary = New-AgentContextSummary -Response $status.Live.Response -ResponsePath $status.Live.ResponsePath -Root $root -Operation 'editorStatus' -Provenance 'live' -RuntimeFresh $true -StatusTokenAgeSeconds 0 -StatusBarrier $statusBarrier -TimingOverrides $statusSummaryTimings -StatusDetails $statusDetails
    }
    catch {
        if (-not $AllowCached) { throw }
        $offline = $true
        $offlineReason = $_.Exception.Message
    }
}

function Get-SessionRecoveryCategory {
    param([Parameter(Mandatory = $true)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $category = Get-SessionExceptionCategory -ErrorRecord $ErrorRecord
    @('status_token_expired', 'status_token_invalid', 'status_token_session_mismatch', 'status_token_operation_mismatch', 'editor_not_idle', 'editor_unavailable') -contains $category
}

foreach ($query in $queries) {
    $envelope = New-SessionEnvelope -Query $query
    $timings = [ordered]@{}
    foreach ($key in $baseTimings.Keys) { $timings[$key] = $baseTimings[$key] }
    if ($querySummaries.Count -eq 0 -and $statusTiming.Count -gt 0) { foreach ($key in $statusTiming.Keys) { $timings[$key] = $statusTiming[$key] } }
    if ($offline) {
        $cache = Find-AgentContextCachedResponse -Directories $directories -Project $root -Envelope $envelope
        $timings.cacheLookupMs = $cache.LookupMs
        if ($cache.Match.Count -gt 0) {
            $cached = $cache.Match[0]
            $summary = New-AgentContextSummary -Response $cached.Response -ResponsePath $cached.Path -Root $root -Operation $query.operation -Provenance 'staleCached' -RuntimeFresh $false -StatusTokenAgeSeconds -1 -TimingOverrides $timings -StaleNote ("Offline cached context is inspection-only: {0}" -f $offlineReason)
            [void]$querySummaries.Add($summary)
        }
        else {
            [void]$querySummaries.Add((New-SessionErrorSummary -Query $query -Category 'editor_unavailable' -Message ("Unity is unavailable and no matching cached response exists. {0}" -f $offlineReason) -ProjectPath $root -Provenance 'staleCached' -Timings $timings))
        }
        continue
    }

    $attempt = 0
    while ($true) {
        try {
            if (-not $SkipStatusBarrier -and $query.operation -ne 'editorStatus') {
                try {
                    $tokenInfo = Assert-AgentContextStatusTokenFresh -Token $statusToken -Ready $ready -RequestedOperation $query.operation -FreshnessSeconds $StatusFreshnessSeconds
                }
                catch {
                    if ((Get-SessionExceptionCategory $_) -ne 'status_token_expired') { throw }
                    # Renew before dispatch. Never replay an already submitted inspection.
                    $status = Invoke-SessionStatusBarrier -Directories $directories -Root $root -Timeout $TimeoutSeconds
                    $statusDetails = $status.Details
                    $statusToken = $status.Token
                    $statusTiming.statusBarrierMs += $status.Timings.statusBarrierMs
                    $tokenInfo = Assert-AgentContextStatusTokenFresh -Token $statusToken -Ready $ready -RequestedOperation $query.operation -FreshnessSeconds $StatusFreshnessSeconds
                }
            }
            elseif ($SkipStatusBarrier) {
                $tokenInfo = [pscustomobject]@{ ageSeconds = -1 }
            }
            else {
                $tokenInfo = [pscustomobject]@{ ageSeconds = 0 }
            }
            $live = Invoke-AgentContextLiveEnvelope -Directories $directories -Envelope $envelope -Seconds $query.timeoutSeconds
            Assert-AgentContextResponseIdentity -Response $live.Response -Ready $ready -Root $root -RequestId $envelope.requestId
            foreach ($key in $live.Timings.Keys) { $timings[$key] = $live.Timings[$key] }
            $provenance = if ([string]$live.Response.provenance -eq 'cached') { 'cached' } else { 'live' }
            $runtimeFresh = if ($SkipStatusBarrier) { $false } else { $true }
            if ($SkipStatusBarrier) {
                $queryBarrier = [pscustomobject]@{ kind = 'skipped'; runtimeFresh = $false; note = 'The caller explicitly skipped status negotiation; Editor idle/play-mode state was not rechecked.' }
            }
            else {
                $queryBarrier = [pscustomobject]@{ kind = 'token'; runtimeFresh = $true; note = 'The session reused its negotiated status token.' }
            }
            $summary = New-AgentContextSummary -Response $live.Response -ResponsePath $live.ResponsePath -Root $root -Operation $query.operation -Provenance $provenance -RuntimeFresh $runtimeFresh -StatusTokenAgeSeconds ([int]$tokenInfo.ageSeconds) -StatusBarrier $queryBarrier -TimingOverrides $timings -StatusDetails $statusDetails
            [void]$querySummaries.Add($summary)
            break
        }
        catch {
            if ($attempt -eq 0 -and $query.operation -ne 'maintainArtifacts' -and -not $DisableCliRecovery -and -not $SkipStatusBarrier -and -not $recoveryUsed -and (Get-SessionRecoveryCategory -ErrorRecord $_)) {
                $attempt++
                $script:recoveryUsed = $true
                $script:cliOriginalFailure=$_.Exception.Message
                if((Get-SessionExceptionCategory -ErrorRecord $_) -in @('editor_unavailable','editor_not_idle')){
                    $script:cliRecovery=Invoke-SceneCliDiagnostics -Root $root -UnityCliPath $UnityCliPath -TimeoutSeconds $CliRecoveryTimeoutSeconds -WaitUntilReady -ExpectedEditorProcessId ([int]$ready.editorProcessId)
                }
                if($cliRecovery.errorCategory -eq 'editor_blocked_by_dialog'){
                    [void]$querySummaries.Add((New-SessionErrorSummary -Query $query -Category 'editor_blocked_by_dialog' -Message (($cliRecovery.errors -join ' ')+' Original failure: '+$cliOriginalFailure) -ProjectPath $root -RuntimeFresh $false -Provenance 'live' -Timings $timings))
                    break
                }
                try {
                    $ready=Assert-AgentContextExporterReady -Root $root -Directories $directories
                    $status = Invoke-SessionStatusBarrier -Directories $directories -Root $root -Timeout $TimeoutSeconds
                    $statusDetails = $status.Details
                    $statusToken = $status.Token
                    $statusBarrier = $status.Barrier
                    foreach ($key in $status.Timings.Keys) { $statusTiming[$key] = [int]$status.Timings[$key] }
                    continue
                }
                catch {
                    $recoveryCategory = Get-SessionExceptionCategory -ErrorRecord $_
                    [void]$querySummaries.Add((New-SessionErrorSummary -Query $query -Category $recoveryCategory -Message $_.Exception.Message -ProjectPath $root -EditorSessionId ([string]$ready.editorSessionId) -RuntimeFresh $false -Provenance 'live' -Timings $timings))
                    break
                }
            }
            $category = Get-SessionExceptionCategory -ErrorRecord $_
            if($category -eq 'response_timeout' -and -not $DisableCliRecovery -and -not $SkipStatusBarrier -and -not $recoveryUsed -and $query.operation -ne 'maintainArtifacts'){
                $script:recoveryUsed=$true;$script:cliOriginalFailure=$_.Exception.Message
                $script:cliRecovery=Invoke-SceneCliDiagnostics -Root $root -UnityCliPath $UnityCliPath -TimeoutSeconds $CliRecoveryTimeoutSeconds -ExpectedEditorProcessId ([int]$ready.editorProcessId)
            }
            [void]$querySummaries.Add((New-SessionErrorSummary -Query $query -Category $category -Message $_.Exception.Message -ProjectPath $root -EditorSessionId ([string]$ready.editorSessionId) -RuntimeFresh (-not $SkipStatusBarrier) -Provenance 'live' -Timings $timings))
            break
        }
    }
}

if ($FinalStatusCheck -and -not $offline -and -not $SkipStatusBarrier -and $cliRecovery.errorCategory -ne 'editor_blocked_by_dialog') {
    try {
        $finalStatus = Invoke-SessionStatusBarrier -Directories $directories -Root $root -Timeout $TimeoutSeconds
        $finalTimings = [ordered]@{}
        foreach ($key in $baseTimings.Keys) { $finalTimings[$key] = 0 }
        foreach ($key in $finalStatus.Timings.Keys) { $finalTimings[$key] = $finalStatus.Timings[$key] }
        $statusSummary = [pscustomobject]@{ initial = $statusSummary; final = (New-AgentContextSummary -Response $finalStatus.Live.Response -ResponsePath $finalStatus.Live.ResponsePath -Root $root -Operation 'editorStatus' -Provenance 'live' -RuntimeFresh $true -StatusTokenAgeSeconds 0 -StatusBarrier $finalStatus.Barrier -TimingOverrides $finalTimings -StatusDetails $finalStatus.Details) }
    }
    catch {
        $statusSummary = [pscustomobject]@{ initial = $statusSummary; finalError = [pscustomobject]@{ code = (Get-SessionExceptionCategory -ErrorRecord $_); message = $_.Exception.Message } }
    }
}

$allProvenance = @($querySummaries | ForEach-Object { $_.provenance } | Select-Object -Unique)
$overallProvenance = if ($allProvenance.Count -eq 1) { $allProvenance[0] } elseif ($allProvenance.Count -eq 0) { if ($offline) { 'staleCached' } else { 'live' } } else { 'mixed' }
$overallFresh = $true
foreach ($item in $querySummaries) { if (-not $item.runtimeFresh) { $overallFresh = $false } }
$totalTimings = [ordered]@{ rootResolutionMs = [int]$rootWatch.ElapsedMilliseconds; readinessCheckMs = [int]$readinessWatch.ElapsedMilliseconds; statusBarrierMs = 0; requestWriteMs = 0; requestQueueDelayMs = 0; unityExecutionMs = 0; responseWaitMs = 0; responseParseMs = 0; cacheLookupMs = 0; resultHandlingMs = 0 }
if ($statusTiming.Contains('statusBarrierMs')) { $totalTimings.statusBarrierMs = [int]$statusTiming.statusBarrierMs }
foreach ($item in $querySummaries) {
    foreach ($key in @('requestWriteMs', 'requestQueueDelayMs', 'unityExecutionMs', 'responseWaitMs', 'responseParseMs', 'cacheLookupMs', 'resultHandlingMs')) { $totalTimings[$key] += [int]$item.timings.$key }
}
$success = $true
foreach ($item in $querySummaries) { if (-not $item.success) { $success = $false } }
$finalTokenAge = -1
if (-not [string]::IsNullOrWhiteSpace($statusToken) -and $null -ne $ready) {
    $finalTokenPayload = Get-AgentContextStatusTokenPayload -Token $statusToken
    try {
        $finalCaptured = [DateTime]::Parse([string]$finalTokenPayload.capturedAtUtc).ToUniversalTime()
        $finalTokenAge = [Math]::Max(0, [int]((Get-Date).ToUniversalTime().Subtract($finalCaptured).TotalSeconds))
    }
    catch { $finalTokenAge = -1 }
}
$finalEditorSessionId = ''
$finalEditorProcessId = 0
$finalActiveScenePath = ''
$finalActiveSceneIsDirty = $null
if ($null -ne $statusDetails) {
    $finalEditorSessionId = [string]$statusDetails.editorSessionId
    $finalEditorProcessId = [int]$statusDetails.editorProcessId
    $finalActiveScenePath = [string]$statusDetails.activeScenePath
    $finalActiveSceneIsDirty = $statusDetails.activeSceneIsDirty
}
$finalErrors = @($querySummaries | Where-Object { -not $_.success } | ForEach-Object { [pscustomobject]@{ operation = $_.operation; category = $_.errorCategory; message = $_.error.message } })
$finalSummary = [ordered]@{}
$finalSummary.clientSummaryVersion = '1'
$finalSummary.success = $success
$finalSummary.projectPath = $root
$finalSummary.editorSessionId = $finalEditorSessionId
$finalSummary.editorProcessId = $finalEditorProcessId
$finalSummary.activeScenePath = $finalActiveScenePath
$finalSummary.activeSceneIsDirty = $finalActiveSceneIsDirty
$finalSummary.provenance = $overallProvenance
$finalSummary.runtimeFresh = $overallFresh
$finalSummary.statusTokenAgeSeconds = $finalTokenAge
$finalSummary.statusToken = $statusToken
$finalSummary.statusBarrier = $statusBarrier
$finalSummary.status = $statusSummary
$finalQueryArray = @($querySummaries | ForEach-Object { $_ })
$finalSummary.queries = $finalQueryArray
$finalSummary.errors = $finalErrors
$finalSummary.timings = $totalTimings
$finalSummary.cliRecovery=[pscustomobject]@{diagnostics=$cliRecovery;originalFailure=$cliOriginalFailure;attempted=($null -ne $cliRecovery)}
$finalSummary.recoveryAttempted = $recoveryUsed
$finalSummary.recoveryAttempts = if ($recoveryUsed) { 1 } else { 0 }
[pscustomobject]$finalSummary
