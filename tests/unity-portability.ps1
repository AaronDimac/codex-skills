#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$scripts = Join-Path $repo 'plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $scripts 'agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $scripts 'unity-serialized-context.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $scripts 'agent-context-client.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('unity portability 雪 ' + [guid]::NewGuid().ToString('N'))
$assertions = 0
function Check($Condition, [string]$Message) { $script:assertions++; if (-not $Condition) { throw $Message } }
function Reject([scriptblock]$Call, [string]$Message) {
    $rejected = $false
    try { & $Call | Out-Null } catch { $rejected = $true }
    Check $rejected $Message
}
New-Item -ItemType Directory -Path $fixture | Out-Null
try {
    $root = Join-Path $fixture 'project'
    foreach ($name in @('Assets', 'Packages', 'ProjectSettings', 'Library/AgentContext/Results')) {
        New-Item -ItemType Directory -Path (Join-Path $root $name) -Force | Out-Null
    }
    Check (Test-Path -LiteralPath (Get-AgentPowerShellPath)) 'The active PowerShell executable resolves'
    Check (Test-AgentPathEqual $root (Join-Path $root '.')) 'Equivalent project paths compare equal'
    Reject { Assert-AgentPathWithinRoot $root (Join-Path $fixture 'project-other/file') } 'Sibling prefixes cannot escape containment'
    Reject { Assert-AgentPathWithinRoot $root (Join-Path $root '../outside') } 'Parent traversal cannot escape containment'
    $result = Join-Path $root 'Library/AgentContext/Results/result.json'
    Check ((Get-AgentContextSafeResultPath $result $root) -ceq (ConvertTo-AgentFullPath $result)) 'Result validation canonicalizes a contained path'
    Reject { Get-AgentContextSafeResultPath (Join-Path $root 'Library/AgentContext/Results-other/result.json') $root } 'Result validation rejects sibling directories'
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    $alias = Join-Path $fixture 'root-alias'
    New-Item -ItemType $linkType -Path $alias -Target $root | Out-Null
    Check (Test-AgentPathEqual $alias $root) 'Existing root aliases canonicalize'
    $nestedAlias = Join-Path $fixture 'library-alias'
    New-Item -ItemType $linkType -Path $nestedAlias -Target (Join-Path $alias 'Library') | Out-Null
    Check (Test-AgentPathEqual $nestedAlias (Join-Path $root 'Library')) 'Aliases in ancestors of a link target also canonicalize'
    $link = Join-Path $root 'Assets/escape'
    New-Item -ItemType $linkType -Path $link -Target $fixture | Out-Null
    Reject { New-SerializedContext $root 'Assets/escape/outside.asset' } 'Saved asset lookup rejects linked descendants'
    New-Item -ItemType $linkType -Path (Join-Path $root 'Library/AgentContext/Results/escape') -Target $fixture | Out-Null
    Reject { Get-AgentContextSafeResultPath (Join-Path $root 'Library/AgentContext/Results/escape/file') $root } 'Result validation rejects linked descendants'
    $outside = Join-Path $fixture 'outside-installation'
    New-Item -ItemType Directory -Path $outside | Out-Null
    $skillLink = Join-Path $root '.agents'
    New-Item -ItemType $linkType -Path $skillLink -Target $outside | Out-Null
    $installer = Join-Path $repo 'scripts/install-agent-skill.ps1'
    Reject { & $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $root -Force -WhatIf } 'Skill installation rejects linked descendants even with Force'
    Remove-Item -LiteralPath $skillLink -Force
    $editorLink = Join-Path $root 'Assets/Editor'
    New-Item -ItemType $linkType -Path $editorLink -Target $outside | Out-Null
    Reject { & (Join-Path $scripts 'install-project.ps1') -UnityProjectRoot $root -Force -WhatIf } 'Project setup rejects linked descendants even with Force'
    Remove-Item -LiteralPath $editorLink -Force
    Check (@(Get-ChildItem -LiteralPath $outside -Force).Count -eq 0) 'Rejected installation leaves external targets unchanged'
    if (-not $IsWindows) {
        Check (-not (Test-AgentPathEqual $root ($root.ToUpperInvariant()))) 'Unix filesystem identities preserve case'
        Reject { Assert-AgentPathWithinRoot $root (Join-Path ($root.ToUpperInvariant()) 'file') } 'Case-only root escapes are rejected'
        $readyPath = Join-Path $root 'Library/AgentContext/exporter-ready.json'
        @{ schemaVersion='3.0'; projectPath=$root.ToUpperInvariant(); editorProcessId=$PID } | ConvertTo-Json | Set-Content -LiteralPath $readyPath
        $diagnostics = Get-AgentContextBridgeDiagnostics -ContextRoot (Join-Path $root 'Library/AgentContext')
        Check (-not $diagnostics.readinessMatchesProject) 'Readiness cannot match a case-distinct project'
        foreach ($options in @(@('-InstallUnityCli'), @('-InstallUnityCli', '-ReplaceUnityCli'), @('-InstallUnityCli', '-WhatIf'))) {
            $output = & (Get-AgentPowerShellPath) -NoProfile -File $installer -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $root @options 2>&1
            Check ($LASTEXITCODE -ne 0 -and ($output | Out-String) -match 'Windows-only') 'Automatic CLI installation fails at preflight on Unix'
            Check (-not (Test-Path (Join-Path $root '.agents'))) 'Unsupported install options leave no skill files'
        }
    } else { Write-Host 'Skipping Unix case-policy and unsupported CLI installation checks on Windows.' }

    $echo = Join-Path $fixture 'argument fixture.exe'
    New-FixtureExecutable -OutputPath $echo -Source 'using System; class Fixture { static void Main(string[] args) { foreach (string arg in args) Console.WriteLine(Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(arg))); } }'
    $arguments = @('two words', 'quote"inside', 'trailing\', '雪', '', 'literal$()')
    $expected = @($arguments | ForEach-Object { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($_)) }) -join "`n"
    foreach ($run in @((Invoke-LocalProcess $echo $arguments $fixture), (Invoke-SceneCliProcess $echo $arguments $fixture))) {
        Check ($run.ExitCode -eq 0 -and ($run.Text.Replace("`r`n", "`n").TrimEnd("`n")) -ceq $expected) 'Process arguments preserve quotes, Unicode, empty strings, and backslashes'
    }

    git -C $root init -q
    git -C $root config user.name Test
    git -C $root config user.email test@invalid
    $asset = Join-Path $root 'Assets/Scene 雪.unity'
    $yaml = "--- !u!1 &1`nGameObject:`n  m_Name: Snow`n  m_IsActive: 1`n"
    foreach ($text in @($yaml, $yaml.Replace("`n", "`r`n"))) {
        [IO.File]::WriteAllText($asset, $text, [Text.UTF8Encoding]::new($false))
        $context = & (Join-Path $scripts 'invoke-unity-asset-context.ps1') -UnityProjectRoot $root -AssetPath 'Assets/Scene 雪.unity' | ConvertFrom-Json
        Check ($context.coverage -eq 'complete') 'Saved analysis handles Unicode paths and LF/CRLF bytes'
    }
    if ($env:USC_CASE_SENSITIVE_ROOT) {
        $caseRoot = Join-Path $env:USC_CASE_SENSITIVE_ROOT ([guid]::NewGuid().ToString('N'))
        try {
            foreach ($name in @('Game', 'game')) {
                foreach ($directory in @('Assets', 'Packages', 'ProjectSettings')) { New-Item -ItemType Directory -Path (Join-Path $caseRoot "$name/$directory") -Force | Out-Null }
            }
            Check (@(Get-ChildItem -LiteralPath $caseRoot -Directory).Count -eq 2) 'The configured filesystem is case-sensitive'
            $resolutionError = $null
            $selectedProject = $null
            try { $selectedProject = & (Join-Path $scripts 'resolve-unity-project-root.ps1') -StartPath $caseRoot }
            catch { $resolutionError = $_.Exception.Message }
            Check ($resolutionError -like 'Multiple Unity projects*') "Case-distinct projects remain ambiguous. Selected: $selectedProject. Error: $resolutionError"
            $game = Join-Path $caseRoot 'Game'
            git -C $game init -q
            git -C $game config user.name Test
            git -C $game config user.email test@invalid
            git -C $game config core.ignorecase false
            foreach ($name in @('Case', 'case')) { [IO.File]::WriteAllText((Join-Path $game "Assets/$name.asset"), $yaml) }
            git -C $game add .
            git -C $game commit -qm base
            foreach ($name in @('Case', 'case')) { [IO.File]::WriteAllText((Join-Path $game "Assets/$name.asset"), $yaml.Replace('m_IsActive: 1', 'm_IsActive: 0')) }
            git -C $game add .
            $summary = & (Join-Path $scripts 'invoke-unity-change-summary.ps1') -UnityProjectRoot $game -Source Index -AssetPaths 'Assets/Case.asset' | ConvertFrom-Json
            Check ($summary.totalFiles -eq 1 -and $summary.files[0].path -ceq 'Assets/Case.asset') 'Summary filters preserve case-distinct file selection'
            $summary = & (Join-Path $scripts 'invoke-unity-change-summary.ps1') -UnityProjectRoot $game -Source Index | ConvertFrom-Json
            Check ($summary.totalFiles -eq 2) 'Changed-path discovery preserves both case-distinct assets'
        } finally {
            [void](Assert-AgentPathWithinRoot $env:USC_CASE_SENSITIVE_ROOT $caseRoot)
            Remove-Item -LiteralPath $caseRoot -Recurse -Force
        }
    } else { Write-Host 'Case-sensitive volume checks require USC_CASE_SENSITIVE_ROOT (set by CI).' }
    Write-Host "Portability tests passed ($assertions assertions)."
} finally {
    [void](Assert-AgentPathWithinRoot ([IO.Path]::GetTempPath()) $fixture)
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
