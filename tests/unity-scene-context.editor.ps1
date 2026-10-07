#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$EditorPath,
    [Parameter(Mandatory = $true)][string]$EditorVersion
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $EditorPath -PathType Leaf)) { throw "Unity Editor executable not found: $EditorPath" }
if ($EditorVersion -notmatch '^\d+\.\d+\.\d+[abfp]\d+$') { throw 'Pass the installed Unity Editor version.' }
$repositoryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('agent-context-editor-' + [Guid]::NewGuid().ToString('N'))
try {
    $destination = Join-Path $fixture 'Assets\Editor\AgentContext'
    New-Item -ItemType Directory -Force -Path $destination, (Join-Path $fixture 'Packages'), (Join-Path $fixture 'ProjectSettings') | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $fixture 'Packages\manifest.json'), '{"dependencies":{}}', $utf8)
    [IO.File]::WriteAllText((Join-Path $fixture 'ProjectSettings\ProjectVersion.txt'), ("m_EditorVersion: {0}" -f $EditorVersion), $utf8)
    $source = Join-Path $repositoryRoot 'plugins\unity-scene-context\skills\unity-scene-context\assets\unity\Editor\AgentContext'
    foreach ($file in Get-ChildItem -LiteralPath $source -Filter '*.cs' -File) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $destination $file.Name)
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'unity-scene-context\BridgeRecoveryCheck.cs') -Destination (Join-Path $fixture 'Assets\Editor\BridgeRecoveryCheck.cs')
    $log = Join-Path $fixture 'editor-check.log'
    $process = Start-Process -FilePath $EditorPath -ArgumentList @('-batchmode', '-nographics', '-projectPath', ('"{0}"' -f $fixture), '-executeMethod', 'BridgeRecoveryCheck.Run', '-logFile', ('"{0}"' -f $log)) -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(180000)) {
        $process.Kill()
        $process.WaitForExit()
        throw "Unity fixture check timed out. Log: $log"
    }
    $result = Join-Path $fixture 'Library\AgentContext\bridge-check-result.txt'
    if ($process.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $result)) {
        throw "Unity fixture check failed (exit $($process.ExitCode)). Log: $log"
    }
    Get-Content -LiteralPath $result
}
finally {
    # Keep failed fixtures and their logs available for diagnosis.
    if ($process -and $process.HasExited -and $process.ExitCode -eq 0 -and (Test-Path -LiteralPath $result)) {
        $resolved = [IO.Path]::GetFullPath($fixture)
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if ($resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and (Split-Path $resolved -Leaf) -like 'agent-context-editor-*') {
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
