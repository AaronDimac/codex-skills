#requires -Version 7.6
#requires -PSEdition Core

<#
.SYNOPSIS
Installs the Unity Scene Context 3 exporter and records managed files.
.PARAMETER InstallUnityPipeline
Installs the optional Unity Pipeline package. The installer suppresses Unity CLI's companion-skill updates when --no-skill is available. Other CLI versions may install or update the unity-pipeline skill in agent clients.
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
    [switch]$Force,
    [switch]$InstallUnityPipeline,
    [switch]$ReplaceUnityPipeline,
    [string]$UnityPipelineVersion,
    [string]$UnityCliPath,
    [switch]$AllowLegacyProjectRoot,
    [ValidateRange(1,600)][int]$WaitForReadySeconds=90
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-pipeline-install.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'agent-context-client.psm1') -DisableNameChecking
Assert-ScenePipelineArguments $InstallUnityPipeline $ReplaceUnityPipeline $UnityPipelineVersion ($PSBoundParameters.ContainsKey('UnityPipelineVersion'))
function FullPath([string]$p){(ConvertTo-AgentFullPath $p)}
function Relative([string]$base,[string]$target){$target.Substring($base.Length).TrimStart('\','/').Replace('\','/')}
$project=FullPath ((Resolve-Path -LiteralPath $UnityProjectRoot).Path)
$requiredRoots=@('Assets','ProjectSettings');if(-not $AllowLegacyProjectRoot){$requiredRoots+='Packages'};foreach($required in $requiredRoots){if(-not(Test-Path -LiteralPath (Join-Path $project $required) -PathType Container)){if($AllowLegacyProjectRoot){throw "UnityProjectRoot is not a Unity project; missing $required at $project"};throw "UnityProjectRoot is not a Unity project; missing $required at $project. Pass -AllowLegacyProjectRoot only for an explicitly supported legacy project."}}
$source=FullPath (Join-Path $PSScriptRoot '../assets/unity/Editor/AgentContext');if(-not(Test-Path -LiteralPath $source -PathType Container)){throw "The bundled Unity exporter is missing: $source"}
$files=@(Get-ChildItem -LiteralPath $source -Filter '*.cs' -File | Sort-Object Name);if(-not $files.Count){throw "The bundled Unity exporter contains no C# files: $source"}
$editor=Join-Path $project 'Assets/Editor';$destination=Join-Path $editor 'AgentContext';$context=Join-Path $project 'Library/AgentContext';$metadataPath=Join-Path $context '.agent-project-installation.json'
foreach($managedPath in @($destination,$metadataPath)){[void](Assert-AgentPathWithinRoot -Root $project -Path $managedPath)}
if(Test-Path -LiteralPath $editor -PathType Leaf){throw "The Unity Editor destination is a file, not a directory: $editor"};if(Test-Path -LiteralPath $destination -PathType Leaf){throw "The exporter destination is a file, not a directory: $destination"}
foreach($file in $files){$target=Join-Path $destination $file.Name;if(Test-Path -LiteralPath $target -PathType Container){throw "The exporter destination is a directory, not a file: $target"};if((Test-Path -LiteralPath $target -PathType Leaf) -and -not $Force){if((Get-FileHash $file.FullName -Algorithm SHA256).Hash -ne (Get-FileHash $target -Algorithm SHA256).Hash){throw "$target has local changes. Re-run with -Force only if you intend to replace them."}}}
$gitRoot=$null;$excludePath=$null;$entries=@();try{$top=(& git -C $project rev-parse --show-toplevel 2>$null);if($LASTEXITCODE -eq 0 -and $top){$gitRoot=FullPath ([string]$top.Trim());$resolved=([string](& git -C $project rev-parse --git-path info/exclude 2>$null)).Trim();if($LASTEXITCODE -ne 0 -or -not $resolved){throw 'Git detected a worktree but could not resolve its local exclude file.'};$excludePath=if([IO.Path]::IsPathRooted($resolved)){[IO.Path]::GetFullPath($resolved)}else{[IO.Path]::GetFullPath((Join-Path $project $resolved))};$exporterMeta=Relative $gitRoot "$destination.meta";$entries=@("/$(Relative $gitRoot $destination)/","/$exporterMeta","/$(Relative $gitRoot $context)/");if(-not(Test-Path -LiteralPath $editor -PathType Container)){$editorMeta=Relative $gitRoot "$editor.meta";$entries+="/$editorMeta"}}}catch{if($_.Exception.Message -like 'Git detected*'){throw};$gitRoot=$null}
if($excludePath){Assert-AgentPlainPath $excludePath}
$existing=if($excludePath -and (Test-Path -LiteralPath $excludePath)){@(Get-Content -LiteralPath $excludePath)}else{@()};$added=@($entries | Where-Object {$_ -notin $existing})
if ($excludePath -and (Test-Path -LiteralPath $excludePath -PathType Container)) { throw "Git exclude location is a directory, not a file: $excludePath" }
$excludeParent = if ($excludePath) { Split-Path -Parent $excludePath } else { $null }
if ($excludeParent -and (Test-Path -LiteralPath $excludeParent -PathType Leaf)) { throw "Git exclude parent is a file: $excludeParent" }
if (Test-Path -LiteralPath $context -PathType Leaf) { throw "Runtime context path is a file, not a directory: $context" }
$previous = if (Test-Path -LiteralPath $metadataPath -PathType Leaf) { Get-Content -Raw -LiteralPath $metadataPath | ConvertFrom-Json -AsHashtable } else { $null }
$ownedEntries = @(@($previous.addedExcludeEntries) + $added | Where-Object { $_ } | Sort-Object -Unique)
$entries = @(@($previous.excludeEntries) + $entries | Where-Object { $_ } | Sort-Object -Unique)
function Write-ProjectMetadata($Metadata) {
    $json = $Metadata | ConvertTo-Json -Depth 10
    if (-not (Test-Path -LiteralPath $metadataPath) -or [IO.File]::ReadAllText($metadataPath).TrimEnd() -cne $json.TrimEnd()) {
        [IO.File]::WriteAllText($metadataPath, $json + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    }
}
$coreInstalled = $false
if ($PSCmdlet.ShouldProcess($destination,'Install Unity Scene Context exporter')) {
    $coreInstalled = $true
    New-Item -ItemType Directory -Path $destination -Force | Out-Null
    foreach ($file in $files) {
        $target = Join-Path $destination $file.Name
        if (-not (Test-Path -LiteralPath $target) -or (Get-FileHash $file.FullName).Hash -ne (Get-FileHash $target).Hash) { Copy-Item -LiteralPath $file.FullName -Destination $target -Force }
    }
    New-Item -ItemType Directory -Path $context -Force | Out-Null
    $managed = @($files | ForEach-Object { [ordered]@{path=(Relative $source $_.FullName);sha256=(Get-FileHash $_.FullName -Algorithm SHA256).Hash} })
    $metadata = [ordered]@{schemaVersion='3.0';installerVersion='4.6.0';projectRoot=$project;managedFiles=$managed;excludePath=$excludePath;excludeEntries=$entries;addedExcludeEntries=$ownedEntries;legacyRuntimePath=(Join-Path $project 'AgentContext')}
    if ($previous.pipeline) { $metadata.pipeline = $previous.pipeline }
    Write-ProjectMetadata $metadata
    if ($excludePath) {
        New-Item -ItemType Directory -Path (Split-Path $excludePath -Parent) -Force | Out-Null
        foreach ($entry in $added) { Add-AgentGitExclusion $excludePath $entry }
    } else { Write-Warning 'No Git worktree was detected. The exporter was installed, but no local ignore entries were added.' }
    Write-Host "Installed Unity Scene Context exporter to $destination. Keep Unity open and focus the Editor; readiness may remain pending."
}
elseif(-not$gitRoot){Write-Warning 'No Git worktree was detected. The exporter would install without local ignore entries.'}

if (-not $WhatIfPreference -and -not $coreInstalled) { return }
$pipelineArguments = @{ Project=$project; InstallUnityPipeline=$InstallUnityPipeline; ReplaceUnityPipeline=$ReplaceUnityPipeline; UnityPipelineVersion=$UnityPipelineVersion; UnityCliPath=$UnityCliPath; WhatIf=[bool]$WhatIfPreference }
# Core preflight has completed. A failed optional package install never rolls back the exporter.
$pipeline = Invoke-ScenePipelineInstall @pipelineArguments
if (-not $WhatIfPreference -and (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
    $metadata = Get-Content -Raw -LiteralPath $metadataPath | ConvertFrom-Json -AsHashtable
    if ($InstallUnityPipeline -or -not $metadata.pipeline) { $metadata.pipeline = $pipeline }
    Write-ProjectMetadata $metadata
}

if (-not $WhatIfPreference) {
    $readyPath = Join-Path $context 'exporter-ready.json'
    $expectedExporter = Get-AgentContextBundledExporterVersion
    $deadline = (Get-Date).ToUniversalTime().AddSeconds($WaitForReadySeconds)
    $ready = $null
    while ((Get-Date).ToUniversalTime() -lt $deadline) {
        if (Test-Path -LiteralPath $readyPath -PathType Leaf) {
            try {
                $candidate = Get-Content -Raw -LiteralPath $readyPath | ConvertFrom-Json
                $running = $true
                try { Get-Process -Id ([int]$candidate.editorProcessId) -ErrorAction Stop | Out-Null } catch { $running = $false }
                if ($candidate.exporterVersion -ceq $expectedExporter -and [string]$candidate.schemaVersion -eq '3.0' -and (Test-AgentPathEqual ([string]$candidate.projectPath) $project) -and $running) { $ready = $candidate; break }
            } catch { }
        }
        Start-Sleep -Milliseconds 250
    }
    if ($null -eq $ready) {
        Write-Warning "Unity exporter installed, activation pending: no matching exporter $expectedExporter schema-3 readiness record and running Unity process appeared within $WaitForReadySeconds seconds. Keep Unity open, focus it, and retry the status preflight."
    } else {
        $client = Join-Path $PSScriptRoot 'invoke-agent-context.ps1'
        try {
            $status = & (Get-AgentPowerShellPath) -NoProfile -ExecutionPolicy Bypass -File $client -Operation editorStatus -VerifyBundledExporter -UnityProjectRoot $project -TimeoutSeconds ([Math]::Max(1, [Math]::Min(30, $WaitForReadySeconds))) 2>&1
            if ($LASTEXITCODE -ne 0) { throw ($status -join [Environment]::NewLine) }
            Write-Host "Unity exporter is ready and editorStatus succeeded for project $project (schema $($ready.schemaVersion))."
        } catch {
            Write-Warning "Unity exporter is installed and readiness is fresh, but editorStatus is still pending: $($_.Exception.Message)"
        }
    }
}
