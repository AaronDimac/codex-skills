#requires -Version 7.6
#requires -PSEdition Core
# Non-model sandbox entry point. The launcher supplies process-scoped Git trust.
$ErrorActionPreference='Stop'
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
@{success=$true;repository=$repository;revisions=@($inputData.revisions)} | ConvertTo-Json -Compress
