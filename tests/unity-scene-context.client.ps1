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

function Start-FakeExporter {
    param([string]$Root, [int]$RequestCount, [string]$TargetProvenance = 'live')
    return Start-Job -ArgumentList $Root, $RequestCount, $TargetProvenance -ScriptBlock {
        param($project, $count, $targetProvenance)
        $handled = @{}
        $deadline = [DateTime]::UtcNow.AddSeconds(15)
        while ($handled.Count -lt $count -and [DateTime]::UtcNow -lt $deadline) {
            foreach ($path in @(Get-ChildItem -LiteralPath (Join-Path $project 'AgentContext\Requests') -Filter '*.request.json' -File -ErrorAction SilentlyContinue)) {
                if ($handled.ContainsKey($path.FullName)) { continue }
                try { $request = Get-Content -Raw -LiteralPath $path.FullName | ConvertFrom-Json } catch { continue }
                $outputPaths = @()
                if ($request.operation -eq 'editorStatus') {
                    $output = Join-Path $project "AgentContext\Results\$($request.requestId).editor-status.json"
                    [ordered]@{ schemaVersion = '2.2'; exporterVersion = 'fixture'; isCompiling = $false; isUpdating = $false; isPlaying = $false; capabilities = [ordered]@{ supportedRequestSchemas = @('2.2'); operations = @('editorStatus','descendantComponents') } } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $output -Encoding UTF8
                    $outputPaths = @($output)
                }
                $provenance = if ($request.operation -eq 'editorStatus') { 'live' } else { $targetProvenance }
                $now = [DateTime]::UtcNow.ToString('o')
                [ordered]@{ schemaVersion = '2.2'; exporterVersion = 'fixture'; request = $request; requestedAtUtc = $now; startedAtUtc = $now; completedAtUtc = $now; requestFingerprint = 'fixture-live'; editorSessionId = 'live-session'; editorProcessId = $PID; projectPath = [IO.Path]::GetFullPath($project); unityVersion = 'fixture'; activeScenePath = ''; provenance = $provenance; success = $true; outputPaths = $outputPaths; outputs = @(); counts = [ordered]@{ scanned=1; matched=1; returned=1; omitted=0; hasMore=$false }; warnings=@() } | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $project "AgentContext\Responses\$($request.requestId).response.json") -Encoding UTF8
                $handled[$path.FullName] = $true
            }
            Start-Sleep -Milliseconds 50
        }
    }
}

New-Item -ItemType Directory -Force -Path (Join-Path $projectRoot 'Assets'), (Join-Path $projectRoot 'ProjectSettings'), (Join-Path $projectRoot 'AgentContext\Responses') | Out-Null
try {
    $request = [ordered]@{
        schemaVersion = '2.2'
        requestId = 'cached-01'
        operation = 'descendantComponents'
        query = [ordered]@{ scenePath = 'Assets/Fixture.unity'; rootPath = 'Root'; componentTypes = @('UnityEngine.Collider') }
        limits = [ordered]@{ maxResults = 50 }
    }
    $response = [ordered]@{
        schemaVersion = '2.2'
        exporterVersion = '2.3.0'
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
    Assert-True ($result.freshness.kind -eq 'staleCached') 'AllowCached must label an offline fallback as staleCached'
    Assert-True (-not $result.freshness.runtimeFresh) 'Cached fallback must not claim runtime freshness'
    Assert-True ($result.editorSessionId -eq 'offline-session') 'Cached fallback must preserve session metadata'
    Assert-True ($result.projectPath -eq [System.IO.Path]::GetFullPath($projectRoot)) 'Nested root discovery must select the cached project'

    $sourceDirectory = Join-Path $projectRoot 'Assets\Editor\AgentContext'
    New-Item -ItemType Directory -Force -Path $sourceDirectory, (Join-Path $projectRoot 'AgentContext\Requests'), (Join-Path $projectRoot 'AgentContext\Results') | Out-Null
    foreach ($name in @('AgentSceneSnapshotExporter.cs','AgentSceneSnapshotExporter.Discovery.cs','AgentSceneSnapshotExporter.Artifacts.cs','AgentContextProjectionProvider.cs')) { Set-Content -LiteralPath (Join-Path $sourceDirectory $name) -Value '// fixture' }
    [ordered]@{ schemaVersion='2.2'; exporterVersion='future-compatible'; projectPath=[IO.Path]::GetFullPath($projectRoot); editorSessionId='live-session'; editorProcessId=$PID } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $projectRoot 'AgentContext\exporter-ready.json') -Encoding UTF8

    $liveJob = Start-FakeExporter -Root $projectRoot -RequestCount 1
    $liveResult = & $client -Operation editorStatus -UnityProjectRoot $projectRoot
    Wait-Job $liveJob | Out-Null; Remove-Job $liveJob
    Assert-True ($liveResult.freshness.kind -eq 'live') 'A newly exported response must be live'
    Get-ChildItem -LiteralPath (Join-Path $projectRoot 'AgentContext\Requests') -Filter '*.request.json' -File | Remove-Item -Force

    $queryPath = Join-Path $testRoot 'query-with-spaces.json'
    Set-Content -LiteralPath $queryPath -Value '{"scenePath":"Assets/Fixture.unity","objectName":"XR - ALUMAPRO","componentTypes":["UnityEngine.Collider"]}' -Encoding UTF8
    $cachedJob = Start-FakeExporter -Root $projectRoot -RequestCount 2 -TargetProvenance cached
    $cachedLiveResult = & $client -Operation descendantComponents -UnityProjectRoot $projectRoot -QueryJsonPath $queryPath
    Wait-Job $cachedJob | Out-Null; Remove-Job $cachedJob
    Assert-True ($cachedLiveResult.freshness.kind -eq 'cached') 'An exact reuse in a verified live session must be cached'

    $failed = $false
    (Get-Content -Raw -LiteralPath (Join-Path $projectRoot 'AgentContext\exporter-ready.json') | ConvertFrom-Json) | ForEach-Object { $_.schemaVersion = '2.0'; $_ } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $projectRoot 'AgentContext\exporter-ready.json') -Encoding UTF8
    try { & $client -Operation editorStatus -StartPath (Join-Path $testRoot 'nested') | Out-Null } catch { $failed = $_.Exception.Message -match 'install-project.ps1 -Force' }
    Assert-True $failed 'Schema mismatch must provide actionable forced reinstall guidance'
    Write-Host "Unity Scene Context client tests passed ($script:assertions assertions)."
}
finally {
    $resolvedTestRoot = [System.IO.Path]::GetFullPath($testRoot)
    $resolvedTemp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolvedTestRoot.StartsWith($resolvedTemp, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $resolvedTestRoot)) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
