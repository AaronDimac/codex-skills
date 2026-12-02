#requires -Version 7.6
#requires -PSEdition Core
# Non-model sandbox entry point. The launcher supplies process-scoped Git trust.
$ErrorActionPreference='Stop'
if ($env:CODEX_APP_TOOLS_PIPE_PATH) { throw 'Worker inherited the Desktop tool transport.' }
$inputData=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'git-access-input.json') -Raw | ConvertFrom-Json -AsHashtable
$repository=& git -C $inputData.project rev-parse --show-toplevel 2>&1
if ($LASTEXITCODE -ne 0) { throw (($repository -join "`n").Substring(0,[Math]::Min(1000,($repository -join "`n").Length))) }
$repository=[IO.Path]::GetFullPath(($repository -join '').Trim())
if ($repository -cne $inputData.repository) { throw 'Unexpected repository identity.' }
foreach ($revision in $inputData.revisions) {
    $resolved=& git -C $inputData.project rev-parse --verify "$revision^{commit}" 2>&1
    if ($LASTEXITCODE -ne 0 -or ($resolved -join '').Trim() -cne $revision) { throw "Unavailable pinned revision: $revision. $($resolved -join ' ')" }
    $null=& git -C $inputData.project cat-file commit $revision 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Cannot read pinned commit: $revision" }
}
$result=@{success=$true;repository=$repository;revisions=@($inputData.revisions)}
if ($inputData.skillPath) { $result.skillSha256=(Get-FileHash -LiteralPath $inputData.skillPath).Hash }
$discoverable=@(Get-Command unity.exe -CommandType Application -All -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -Unique)
if ($inputData.unityCli) {
    $env:UNITY_NO_UPDATE_CHECK='1'
    $env:UNITY_NO_CLI_INVOKED_TELEMETRY='1'
    $cli=$inputData.unityCli.path
    if ($discoverable.Count -ne 1 -or $discoverable[0] -ne $cli) { throw 'Treatment PATH does not select only the pinned Unity CLI.' }
    $hash=(Get-FileHash -LiteralPath $cli -Algorithm SHA256).Hash
    $version=& $cli --version
    if ($LASTEXITCODE -ne 0) { throw 'Unity CLI version probe failed in worker sandbox.' }
    $result.unityCli=@{version=($version -join '').Trim();sha256=$hash}
} elseif ($discoverable.Count) {
    throw 'Unity CLI is discoverable on the control PATH.'
}
if ($inputData.expectedEditorSession) {
    Import-Module (Join-Path (Split-Path $inputData.skillPath) 'scripts/unity-workflow-benchmark.psm1') -DisableNameChecking
    $result.editorSessionId=Get-WorkflowBenchmarkEditorSession $inputData.project
}
$result | ConvertTo-Json -Compress
