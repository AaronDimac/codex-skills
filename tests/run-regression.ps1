#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$expected = (Get-Content -Raw (Join-Path $PSScriptRoot 'toolchain.json') | ConvertFrom-Json).powershellVersion
if ($PSVersionTable.PSVersion.ToString() -ne $expected) {
    throw "Regression tests require PowerShell $expected; running $($PSVersionTable.PSVersion). Install the pinned version from https://github.com/PowerShell/PowerShell/releases/tag/v$expected."
}
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$shell = Get-AgentPowerShellPath
foreach ($tool in @('git', 'python')) { Get-Command $tool -CommandType Application -ErrorAction Stop | Out-Null }
Write-Host "PowerShell $($PSVersionTable.PSVersion) ($shell)"
git --version
python --version
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
$suites = @('toolchain.regression.ps1', 'installers.regression.ps1', 'installer-menu.regression.ps1', 'uninstallers.regression.ps1', 'unity-scene-context.client.ps1',
    'unity-serialized-context.ps1', 'unity-review-context.ps1', 'unity-focused-callback-arguments.ps1', 'unity-dependency-free.ps1', 'unity-vcs-diff.ps1', 'unity-cli-support.ps1', 'unity-pipeline-installer.ps1')
$failed = @()
$suites += 'unity-portability.ps1'
$suites += 'unity-context-benchmark.ps1'
$suites += 'unity-workflow-benchmark.ps1'
$suites += 'release-checks.tests.ps1'
if ($IsWindows) { $suites += @('unity-cli-installer.ps1', 'installer-wizard.regression.ps1', 'unity-wizard-setup.ps1') }
else { Write-Host 'Skipping Windows-only automatic CLI installer and desktop wizard suites.' }
Push-Location $root
try {
    python (Join-Path $PSScriptRoot 'bootstrap-powershell.tests.py')
    if ($LASTEXITCODE -ne 0) { $failed += 'PowerShell bootstrap tests' }
    python (Join-Path $PSScriptRoot 'benchmark-fixtures.tests.py')
    if ($LASTEXITCODE -ne 0) { $failed += 'benchmark fixture safety tests' }
    foreach ($suite in $suites) {
        Write-Host "Running $suite"
        & $shell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $suite)
        if ($LASTEXITCODE -ne 0) { $failed += $suite }
    }
    git diff --check
    if ($LASTEXITCODE -ne 0) { $failed += 'git diff --check' }
    python (Join-Path $PSScriptRoot 'validate-plugins.py')
    if ($LASTEXITCODE -ne 0) { $failed += 'plugin validation' }
}
finally { Pop-Location }
if ($failed.Count) { throw "Regression failures: $($failed -join ', ')" }
Write-Host 'All regression suites and repository checks passed.'
