<##
.SYNOPSIS
Submits a bounded Unity Scene Context query.

.PARAMETER UnityProjectRoot
The Unity project root: the folder that directly contains both Assets and
ProjectSettings. In Unity Hub, use the project's context menu and choose
"Show in Explorer", then copy the path of the highlighted folder—not the
breadcrumb path, which commonly names only the containing folder.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Operation,

    [string]$UnityProjectRoot,

    [string]$StartPath = (Get-Location).Path,

    [string]$QueryJson = '{}',

    [string]$LimitsJson = '{}',

    [int]$TimeoutSeconds = 60,

    [switch]$AllowCached,

    [switch]$PruneArtifacts,

    [switch]$PruneDryRun,

    [int]$RetentionDays = 30,

    [int]$MaxRequestGroups = 200
)

$ErrorActionPreference = 'Stop'
$requiredSchemaVersion = '2.1'
if (($PruneArtifacts -or $PruneDryRun) -and $Operation -ne 'maintainArtifacts') { throw '-PruneArtifacts and -PruneDryRun require -Operation maintainArtifacts.' }
if ($Operation -eq 'maintainArtifacts' -and -not $PruneArtifacts) { throw 'Artifact maintenance deletes nothing unless -PruneArtifacts is explicitly set.' }
if ($Operation -eq 'maintainArtifacts' -and $AllowCached) { throw 'Artifact maintenance requires a live exporter and cannot use -AllowCached.' }

function ConvertTo-NormalizedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
}

function Test-UnityProjectRoot {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Test-Path -LiteralPath (Join-Path $Path 'Assets') -PathType Container) -and
        (Test-Path -LiteralPath (Join-Path $Path 'ProjectSettings') -PathType Container)
}

function Resolve-UnityProjectRoot {
    param(
        [string]$ExplicitRoot,
        [Parameter(Mandatory = $true)][string]$SearchStart
    )

    if (-not [string]::IsNullOrWhiteSpace($ExplicitRoot)) {
        $resolved = ConvertTo-NormalizedPath (Resolve-Path -LiteralPath $ExplicitRoot).Path
        if (-not (Test-UnityProjectRoot $resolved)) {
            throw "ProjectRoot is not a Unity project; expected Assets and ProjectSettings: $resolved"
        }
        return $resolved
    }

    $start = ConvertTo-NormalizedPath (Resolve-Path -LiteralPath $SearchStart).Path
    if (Test-Path -LiteralPath $start -PathType Leaf) {
        $start = Split-Path -Parent $start
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    $current = $start
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if (Test-UnityProjectRoot $current) { $candidates.Add($current) }
        $parent = Split-Path -Parent $current
        if ($parent -eq $current) { break }
        $current = $parent
    }

    # A repository may contain a nested Unity project. Keep the recursive search
    # bounded to avoid walking generated Library/Temp trees indefinitely.
    foreach ($assetsDirectory in @(Get-ChildItem -LiteralPath $start -Directory -Filter Assets -Recurse -Depth 4 -Force -ErrorAction SilentlyContinue)) {
        $candidate = Split-Path -Parent $assetsDirectory.FullName
        if ((Test-UnityProjectRoot $candidate) -and -not $candidates.Contains($candidate)) {
            $candidates.Add($candidate)
        }
    }

    $unique = @($candidates | Sort-Object -Unique)
    if ($unique.Count -eq 0) { throw "Could not find a Unity project below or above $start" }
        if ($unique.Count -gt 1) { throw "Multiple Unity projects found; pass -UnityProjectRoot explicitly: $($unique -join ', ')" }
    return $unique[0]
}

function Read-JsonObject {
    param([Parameter(Mandatory = $true)][string]$Json, [Parameter(Mandatory = $true)][string]$Name)
    try { return ($Json | ConvertFrom-Json) }
    catch { throw "$Name must be valid JSON: $($_.Exception.Message)" }
}

function Get-ContextDirectories {
    param([Parameter(Mandatory = $true)][string]$Root)
    $context = Join-Path $Root 'AgentContext'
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

function Assert-ExporterReady {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Directories)
    $sourceDirectory = Join-Path $Root 'Assets\Editor\AgentContext'
    foreach ($source in @('AgentSceneSnapshotExporter.cs', 'AgentSceneSnapshotExporter.Discovery.cs', 'AgentSceneSnapshotExporter.Artifacts.cs', 'AgentContextProjectionProvider.cs')) {
        if (-not (Test-Path -LiteralPath (Join-Path $sourceDirectory $source) -PathType Leaf)) {
            throw "Unity exporter source is missing: $(Join-Path $sourceDirectory $source)"
        }
    }

    $readyPath = Join-Path $Directories.Root 'exporter-ready.json'
    if (-not (Test-Path -LiteralPath $readyPath -PathType Leaf)) {
        throw "Exporter readiness is missing. Keep Unity open and focus the Editor until exporter-ready.json appears."
    }
    $ready = Get-Content -Raw -LiteralPath $readyPath | ConvertFrom-Json
    if ((ConvertTo-NormalizedPath $ready.projectPath) -ne (ConvertTo-NormalizedPath $Root)) {
        throw "Exporter readiness belongs to a different project: $($ready.projectPath)"
    }
    if ($ready.schemaVersion -ne $requiredSchemaVersion) {
        throw "Exporter schema mismatch; this client requires $requiredSchemaVersion but found $($ready.schemaVersion). Pull the repository and run install-project.ps1 -Force, then let Unity compile."
    }
    try { Get-Process -Id ([int]$ready.editorProcessId) -ErrorAction Stop | Out-Null }
    catch { throw "The Editor process from exporter-ready.json is not running; cached data may be used only with -AllowCached." }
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
    $matches = foreach ($path in @(Get-ChildItem -LiteralPath $ResponsesDirectory -Filter '*.response.json' -File -ErrorAction SilentlyContinue)) {
        try { $response = Get-Content -Raw -LiteralPath $path.FullName | ConvertFrom-Json } catch { continue }
        if (-not $response.success -or (ConvertTo-NormalizedPath $response.projectPath) -ne (ConvertTo-NormalizedPath $Project)) { continue }
        if ($null -eq $response.request -or $response.request.operation -ne $Envelope.operation) { continue }
        if (-not (Test-JsonSubset $Envelope.query $response.request.query)) { continue }
        if (-not (Test-JsonSubset $Envelope.limits $response.request.limits)) { continue }
        [pscustomobject]@{ Response = $response; Path = $path.FullName }
    }
    return @($matches | Sort-Object { $_.Response.completedAtUtc } -Descending | Select-Object -First 1)
}

function New-Summary {
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)][string]$ResponsePath, [Parameter(Mandatory = $true)]$Freshness)
    return [pscustomobject]@{
        requestId = if ($null -eq $Response.request) { '' } else { $Response.request.requestId }
        success = $Response.success
        responsePath = $ResponsePath
        projectPath = $Response.projectPath
        editorSessionId = $Response.editorSessionId
        outputPaths = $Response.outputPaths
        outputs = $Response.outputs
        counts = $Response.counts
        warnings = $Response.warnings
        error = $Response.error
        freshness = $Freshness
    }
}

$query = Read-JsonObject -Json $QueryJson -Name 'QueryJson'
$limits = Read-JsonObject -Json $LimitsJson -Name 'LimitsJson'
$root = Resolve-UnityProjectRoot -ExplicitRoot $UnityProjectRoot -SearchStart $StartPath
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
    $statusEnvelope = [ordered]@{
        schemaVersion = $requiredSchemaVersion
        requestId = New-RequestId
        operation = 'editorStatus'
        query = [pscustomobject]@{}
        limits = [pscustomobject]@{}
    }
    $status = Invoke-LiveEnvelope -Directories $directories -Envelope $statusEnvelope -Seconds $TimeoutSeconds
    if (-not $status.success) { throw "Unity Editor status failed: $($status.error.message)" }
    $statusOutput = $status.outputPaths | Where-Object { $_ -like '*editor-status.json' } | Select-Object -First 1
    if ($statusOutput) {
        $statusDetails = Get-Content -Raw -LiteralPath $statusOutput | ConvertFrom-Json
        Assert-CapabilityRecord -StatusDetails $statusDetails -RequestedOperation $Operation
        if ($statusDetails.isCompiling -or $statusDetails.isUpdating -or $statusDetails.isPlaying) {
            throw 'Unity Editor is not idle; wait for compilation/update/play mode to finish and retry.'
        }
    }
}

$response = Invoke-LiveEnvelope -Directories $directories -Envelope $envelope -Seconds $TimeoutSeconds
$responsePath = Join-Path $directories.Responses ($envelope.requestId + '.response.json')
if (-not $response.success) {
    New-Summary -Response $response -ResponsePath $responsePath -Freshness ([pscustomobject]@{ kind = if ($response.provenance -eq 'cached') { 'cached' } else { 'live' }; runtimeFresh = $true; projectPath = $root; editorSessionId = $response.editorSessionId; exportedAtUtc = $response.completedAtUtc })
    throw "Unity request failed: $($response.error.message)"
}

if ($Operation -eq 'editorStatus') {
    $statusOutput = $response.outputPaths | Where-Object { $_ -like '*editor-status.json' } | Select-Object -First 1
    if (-not $statusOutput) { throw 'The editorStatus response did not provide an editor-status output.' }
    $statusDetails = Get-Content -Raw -LiteralPath $statusOutput | ConvertFrom-Json
    Assert-CapabilityRecord -StatusDetails $statusDetails -RequestedOperation $Operation
}

$freshness = [pscustomobject]@{
    kind = if ($response.provenance -eq 'cached') { 'cached' } else { 'live' }
    runtimeFresh = $true
    projectPath = $root
    editorSessionId = $response.editorSessionId
    exportedAtUtc = $response.completedAtUtc
}
New-Summary -Response $response -ResponsePath $responsePath -Freshness $freshness
