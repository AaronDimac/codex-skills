[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repositoryRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$client = Join-Path $repositoryRoot 'plugins\unity-scene-context\skills\unity-scene-context\scripts\invoke-agent-context.ps1'
$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('unity-scene-context-client-' + [Guid]::NewGuid().ToString('N'))
$projectRoot = Join-Path $testRoot 'nested\SampleProject'
$script:assertions = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    $script:assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot 'Assets'), (Join-Path $projectRoot 'ProjectSettings'), (Join-Path $projectRoot 'AgentContext\Responses') | Out-Null
try {
    $request = [ordered]@{
        schemaVersion = '2.0'
        requestId = 'cached-01'
        operation = 'descendantComponents'
        query = [ordered]@{ scenePath = 'Assets/Fixture.unity'; rootPath = 'Root'; componentTypes = @('UnityEngine.Collider') }
        limits = [ordered]@{ maxResults = 50 }
    }
    $response = [ordered]@{
        schemaVersion = '2.0'
        exporterVersion = '2.1.0'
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
    $responsePath = Join-Path $projectRoot 'AgentContext\Responses\cached-01.response.json'
    $response | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $responsePath -Encoding UTF8

    $result = & $client -Operation descendantComponents -StartPath (Join-Path $testRoot 'nested') -AllowCached
    Assert-True ($result.freshness.kind -eq 'cached') 'AllowCached must label a fallback as cached'
    Assert-True (-not $result.freshness.runtimeFresh) 'Cached fallback must not claim runtime freshness'
    Assert-True ($result.editorSessionId -eq 'offline-session') 'Cached fallback must preserve session metadata'
    Assert-True ($result.projectPath -eq [System.IO.Path]::GetFullPath($projectRoot)) 'Nested root discovery must select the cached project'

    $failed = $false
    try { & $client -Operation editorStatus -StartPath (Join-Path $testRoot 'nested') | Out-Null } catch { $failed = $true }
    Assert-True $failed 'Live-only requests must fail when no ready Editor exists'
    Write-Host "Unity Scene Context client tests passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolvedTestRoot.StartsWith($resolvedTemp, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
