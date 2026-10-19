#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$root = Split-Path $PSScriptRoot
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('toolchain fixture ' + [guid]::NewGuid().ToString('N'))
$assertions = 0
function Check($condition, $message) { $script:assertions++; if (-not $condition) { throw $message } }
function Test-RuntimeGuards([string]$Source) {
    $normalized = $Source.Replace("`r`n", "`n")
    return $normalized -match '(?m)^#requires -Version 7\.6$' -and $normalized -match '(?m)^#requires -PSEdition Core$'
}
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $guards = "#requires -Version 7.6`n#requires -PSEdition Core`n"
    Check (Test-RuntimeGuards $guards) 'LF runtime guards accepted'
    Check (Test-RuntimeGuards ($guards.Replace("`n", "`r`n"))) 'CRLF runtime guards accepted'
    foreach ($invalid in @('', $guards.Replace('7.6', '7.5'), $guards.Replace('Core', 'Desktop'), $guards.Replace('#requires', '##requires'))) {
        Check (-not (Test-RuntimeGuards $invalid)) 'Missing, incorrect, or commented guards rejected'
    }
    $exe = Join-Path $fixture 'fake cli.exe'
    New-FixtureExecutable -Source 'using System; class Fixture { static int Main(string[] args) { Console.Write(args[0]); return 7; } }' -OutputPath $exe
    $text = & $exe 'argument with spaces'
    Check ($LASTEXITCODE -eq 7 -and $text -eq 'argument with spaces') 'Executable preserves output, exit code, and spaced arguments'
    foreach ($case in @('invalid', 'missing')) {
        $failed = $false
        try {
            $params = @{Source='not valid C#'; OutputPath=(Join-Path $fixture "$case.exe")}
            if ($case -eq 'missing') { $params.CompilerPath = Join-Path $fixture 'missing compiler.exe' }
            New-FixtureExecutable @params
        } catch { $failed = $_.Exception.Message -match $(if ($case -eq 'invalid') { 'compilation failed' } else { 'compiler unavailable' }) }
        Check $failed "Actionable $case compiler failure"
        Check (-not (Test-Path (Join-Path $fixture "$case.exe"))) 'Failed compilation leaves no executable'
    }
    Check (@(Get-ChildItem $fixture -Filter '*.cs').Count -eq 0) 'Temporary sources cleaned up'
    foreach ($directory in @('scripts', 'plugins', 'tests')) {
        foreach ($file in Get-ChildItem (Join-Path $root $directory) -Recurse -File | Where-Object Extension -in '.ps1', '.psm1') {
            $source = Get-Content -Raw -LiteralPath $file.FullName
            $tokens = $null
            $parseErrors = $null
            [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            Check ($parseErrors.Count -eq 0) "PowerShell syntax errors: $file"
            Check (Test-RuntimeGuards $source) "Runtime guard missing: $file"
            # This suite alone launches the old shell to prove rejection before side effects.
            if ($file.FullName -ne $PSCommandPath) {
                Check ($source -notmatch '(?i)powershell\.exe|ConsoleApplication|WindowsApplication') "Legacy launch or executable Add-Type fixture: $file"
            }
        }
    }
    if ($IsWindows) {
    $oldShell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $target = Join-Path $fixture 'must not install'
    $errorText = & $oldShell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts/install-agent-skill.ps1') -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $target 2>&1
    Check ($LASTEXITCODE -ne 0 -and ($errorText | Out-String) -match '7\.6|Core') 'Windows PowerShell rejects the installer runtime requirement'
    Check (-not (Test-Path $target)) 'Rejected installer writes no files'
    } else { Write-Host 'Skipping Windows PowerShell 5.1 rejection check: Windows-only runtime.' }
    $runnerCopy = Join-Path $fixture 'run-regression.ps1'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'run-regression.ps1') -Destination $runnerCopy
    [IO.File]::WriteAllText((Join-Path $fixture 'toolchain.json'), '{"powershellVersion":"7.6.5"}')
    $mismatch = & (Get-AgentPowerShellPath) -NoProfile -File $runnerCopy 2>&1
    Check ($LASTEXITCODE -ne 0 -and ($mismatch | Out-String) -match 'require PowerShell 7\.6\.5') 'Regression runner rejects version drift before testing'
    Write-Host "Toolchain tests passed ($assertions assertions)."
} finally {
    $full = [IO.Path]::GetFullPath($fixture)
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    if ($full.StartsWith($temp, (Get-AgentPathComparison))) { Remove-Item -LiteralPath $full -Recurse -Force }
}
