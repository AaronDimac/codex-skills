#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = Join-Path $tempRoot ('agent-skill-menu-' + [guid]::NewGuid().ToString('N'))
$source = Join-Path $root 'source checkout'
$installer = Join-Path $source 'scripts/install-agent-skill.ps1'

function Assert-Menu([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

function New-FixtureDirectory([string]$Name) {
    (New-Item -ItemType Directory -Path (Join-Path $root $Name) -Force).FullName
}

function New-FixtureSkill([string]$Plugin, [string]$Name, [string]$Description, [string]$Title) {
    $skill = New-FixtureDirectory "source checkout/plugins/$Plugin/skills/$Name"
    $manifest = New-FixtureDirectory "source checkout/plugins/$Plugin/.codex-plugin"
    @{ name=$Plugin; version='1.0.0'; description=$Description; interface=@{ displayName=$Title } } |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $manifest 'plugin.json')
    Set-Content -LiteralPath (Join-Path $skill 'SKILL.md') -Value "source $Name"
    $skill
}

function Invoke-FixtureMenu([string[]]$Answers, [string]$InstallerPath = $installer, [scriptblock]$OnApply, [string]$StandardCliPath) {
    $queue = [Collections.Generic.Queue[string]]::new($Answers)
    $lines = [Collections.Generic.List[string]]::new()
    $failure = $null
    try {
        Show-SkillInstallationMenu -InstallerPath $InstallerPath -RepositoryRoot $source -StandardCliPath $StandardCliPath -ReadLine {
            if ($queue.Count -gt 0) {
                $answer = $queue.Dequeue()
                if ($answer -eq 'apply-after-edit') { & $OnApply; return '1' }
                $answer
            }
        } 3>&1 6>&1 | ForEach-Object { $lines.Add([string]$_) }
    } catch { $failure = $_.Exception.Message }
    Assert-Menu ($queue.Count -eq 0) "Menu stopped before consuming fixture answers. $failure`n$($lines -join "`n")"
    [pscustomobject]@{ Text = $lines -join "`n"; Error = $failure }
}

$previousFixture = $env:CODEX_SKILL_MENU_FIXTURE
try {
    $env:CODEX_SKILL_MENU_FIXTURE = $root
    $scriptFolder = New-FixtureDirectory 'source checkout/scripts'
    foreach ($file in @('agent-platform.psm1', 'agent-skill-installation.psm1', 'agent-skill-installation-menu.ps1', 'install-agent-skill.ps1')) {
        Copy-Item -LiteralPath (Join-Path $repo "scripts/$file") -Destination $scriptFolder
    }
    Import-Module (Join-Path $scriptFolder 'agent-skill-installation.psm1')
    . (Join-Path $scriptFolder 'agent-skill-installation-menu.ps1')
    $localSkill = New-FixtureSkill 'local-plugin' 'local-addon' 'Review release notes.' 'Release Helper'
    $unitySkill = New-FixtureSkill 'unity-scene-context' 'unity-scene-context'
    $null = New-FixtureSkill 'windows-wizard-ux' 'windows-wizard-ux'
    $workspace = New-FixtureDirectory 'first workspace'
    $otherWorkspace = New-FixtureDirectory 'another [workspace]'

    $listed = @(& $installer -List)
    Assert-Menu (($listed.Name -join ',') -ceq 'local-addon,unity-scene-context,windows-wizard-ux' -and
        $listed[0].PluginVersion -eq '1.0.0' -and $listed[0].Description -eq 'Review release notes.') 'Catalog did not discover the local skill and manifest metadata.'
    $result = Invoke-FixtureMenu @('', '/RELEASE HELPER', '1', '/no-match', '1', '/WINDOWS', '3', '/',
        '/RELEASE NOTES', '1,1', '', '2', '', $otherWorkspace, '2', 'q')
    Assert-Menu (-not $result.Error -and $result.Text -match 'Select at least one skill' -and
        $result.Text -match '1\) \[ \] Release Helper \[local-addon\] v1\.0\.0' -and
        $result.Text -match 'No skills match that filter\.\s+1 selected \(1 hidden by filter\): local-addon' -and
        $result.Text -match 'Choose a number from the visible list' -and
        $result.Text -match '3\) \[ \] windows-wizard-ux' -and
        $result.Text -match '2 selected \(1 hidden by filter\): local-addon, windows-wizard-ux' -and
        $result.Text -match 'Selected skills: windows-wizard-ux' -and
        $result.Text -match '3\) \[x\] windows-wizard-ux') "Catalog filtering, toggling, or selection retention on edit failed.`n$($result.Text)"

    $result = Invoke-FixtureMenu @('1,3', '', '7', '', '2', '', $otherWorkspace, '3')
    Assert-Menu (-not $result.Error -and $result.Text -match 'local-addon \(User\)' -and $result.Text -match 'windows-wizard-ux \(Workspace\)') 'Mixed scopes or cancel failed.'
    Assert-Menu (-not (Test-Path -LiteralPath (Join-Path $otherWorkspace '.claude'))) 'Cancel wrote workspace files.'
    $result = Invoke-FixtureMenu @('1', '', '1', '2', $workspace)
    Assert-Menu ($result.Text -match 'Installation cancelled' -and -not (Test-Path -LiteralPath (Join-Path $workspace '.agents'))) 'EOF must cancel before writing.'
    Set-Content -LiteralPath (Join-Path $localSkill 'old.txt') -Value 'obsolete fixture'
    $result = Invoke-FixtureMenu @('9', '1,3', '/WINDOWS', '', 'codex', '1,7,1', '2', (Join-Path $root 'missing'), $workspace, '2', '', $otherWorkspace, '1')
    Assert-Menu (-not $result.Error -and $result.Text -match 'Choose a number' -and $result.Text -match 'Enter an existing folder') "Invalid input or apply failed. $($result.Error)`n$($result.Text)"
    Assert-Menu (([regex]::Matches($result.Text, '(?m)^Completed local-addon').Count -eq 1) -and
        $result.Text -match '\[Codex, Agents\]' -and $result.Text -match 'Selected skills: local-addon, windows-wizard-ux' -and
        $result.Text -match 'Files: 2 to add, 0 already match') 'Review omitted the hidden selection, shared clients, or planned files.'
    $installed = Join-Path $workspace '.agents/skills/local-addon/SKILL.md'
    Assert-Menu ((Test-Path -LiteralPath $installed) -and (Test-Path -LiteralPath (Join-Path $otherWorkspace '.claude/skills/windows-wizard-ux/SKILL.md'))) 'Independent skill selections did not install.'

    Set-Content -LiteralPath $installed -Value 'custom version'
    Remove-Item -LiteralPath (Join-Path $localSkill 'old.txt')
    $result = Invoke-FixtureMenu @('1', '', '1,2', '2', $workspace, '1', '2')
    Assert-Menu ($result.Text -match 'Replace .*SKILL\.md' -and $result.Text -match 'Remove obsolete managed file .*old\.txt' -and
        (Test-Path -LiteralPath (Join-Path (Split-Path $installed) 'old.txt')) -and
        (Get-Content -LiteralPath $installed) -eq 'custom version') 'Review omitted planned changes or wrote files after declining replacement.'
    Assert-Menu (-not (Test-Path -LiteralPath (Join-Path $workspace '.claude'))) 'Declining a replacement still applied the batch.'
    $result = Invoke-FixtureMenu @('1', '', '1', '2', $workspace, '2', 'apply-after-edit') -OnApply {
        Set-Content -LiteralPath $installed -Value 'changed since review'
    }
    Assert-Menu ($result.Error -match 'changed after review' -and (Get-Content -LiteralPath $installed) -eq 'changed since review') 'An approved file changed after review and was overwritten.'
    $result = Invoke-FixtureMenu @('1', '', '1', '2', $workspace, '2', '1')
    Assert-Menu (-not $result.Error -and (Get-Content -LiteralPath $installed) -eq 'source local-addon') 'Approved replacement did not apply.'

    $null = New-FixtureDirectory 'blocked/.claude/skills/local-addon/SKILL.md'
    $blockedWorkspace = Join-Path $root 'blocked'
    $result = Invoke-FixtureMenu @('1', '', '1,2', '2', $blockedWorkspace, '2')
    Assert-Menu ($result.Text -match 'directory blocks installation' -and -not (Test-Path -LiteralPath (Join-Path $blockedWorkspace '.agents'))) 'A blocked preflight permitted a different destination to write.'
    $null = New-FixtureDirectory 'blocked/.gemini/skills/local-addon/.agent-skill-installation.json'
    $result = Invoke-FixtureMenu @('1', '', '1,3', '2', $blockedWorkspace, '2')
    Assert-Menu ($result.Text -match 'directory blocks installation metadata' -and -not (Test-Path -LiteralPath (Join-Path $blockedWorkspace '.agents'))) 'A metadata directory must block the batch before writes.'

    $failureInstaller = Join-Path $scriptFolder 'fixture-failure.ps1'
    Set-Content -LiteralPath $failureInstaller -Value @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$Name, [string]$Provider, [string]$Scope, [string]$RepoRoot)
if (-not $WhatIfPreference -and $Provider -eq 'Claude') { exit 17 }
& (Join-Path $PSScriptRoot 'install-agent-skill.ps1') @PSBoundParameters
'@
    $partial = New-FixtureDirectory 'partial'
    $result = Invoke-FixtureMenu @('1', '', '1,2,3', '2', $partial, '1') -InstallerPath $failureInstaller
    Assert-Menu ($result.Error -match 'Failed .*\[Claude\].*17' -and $result.Text -match 'Completed .*\[Codex\]' -and $result.Text -match 'Pending .*\[Gemini\]') "Apply failure did not identify completed, failed, and pending operations. $($result.Error)`n$($result.Text)"
    Assert-Menu ((Test-Path -LiteralPath (Join-Path $partial '.agents/skills/local-addon/SKILL.md')) -and -not (Test-Path -LiteralPath (Join-Path $partial '.gemini'))) 'Apply did not stop after failure.'

    $unityScripts = New-FixtureDirectory 'source checkout/plugins/unity-scene-context/skills/unity-scene-context/scripts'
    $references = New-FixtureDirectory 'source checkout/plugins/unity-scene-context/skills/unity-scene-context/references'
    $exporter = New-FixtureDirectory 'source checkout/plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext'
    Set-Content -LiteralPath (Join-Path $references 'unity-cli-dependency.json') -Value '{"requiredVersion":"1.1.0"}'
    Set-Content -LiteralPath (Join-Path $exporter 'Fixture.cs') -Value 'exporter fixture'
    Set-Content -LiteralPath (Join-Path $unityScripts 'unity-setup.psm1') -Value @'
function Get-SceneSetupCli($UnityCliPath, [switch]$IncludeStandardInstallation) {
    $standard = Join-Path $env:CODEX_SKILL_MENU_FIXTURE 'local app data/Unity/bin/unity.exe'
    $path = if ($UnityCliPath) { $UnityCliPath } elseif (Test-Path -LiteralPath $standard) { $standard } else { Join-Path $env:CODEX_SKILL_MENU_FIXTURE 'existing-unity' }
    @{ path=$path; version='1.0.0'; classification='tested'; state='outdated' }
}
function Get-SceneSetupPipeline($Project) { @{ version='file:local-pipeline'; state='custom' } }
function Install-SceneSetupCli {
    Add-Content -LiteralPath (Join-Path $env:CODEX_SKILL_MENU_FIXTURE 'unity-actions.log') -Value 'install-cli'
    Join-Path $env:CODEX_SKILL_MENU_FIXTURE 'local app data/Unity/bin/unity.exe'
}
Export-ModuleMember -Function Get-SceneSetupCli, Get-SceneSetupPipeline, Install-SceneSetupCli
'@
    Copy-Item -LiteralPath (Join-Path $repo 'plugins/unity-scene-context/skills/unity-scene-context/scripts/unity-pipeline-install.psm1') -Destination $unityScripts
    Copy-Item -LiteralPath (Join-Path $scriptFolder 'agent-platform.psm1') -Destination $unityScripts
    Set-Content -LiteralPath (Join-Path $unityScripts 'install-project.ps1') -Value @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$UnityProjectRoot, [string]$UnityCliPath, [switch]$InstallUnityPipeline, [switch]$ReplaceUnityPipeline, [string]$UnityPipelineVersion, [switch]$Force)
if ($PSCmdlet.ShouldProcess($UnityProjectRoot, 'Install exporter fixture')) {
    Add-Content -LiteralPath (Join-Path $env:CODEX_SKILL_MENU_FIXTURE 'unity-actions.log') -Value "exporter|$UnityProjectRoot|$UnityCliPath|$InstallUnityPipeline|$ReplaceUnityPipeline|$UnityPipelineVersion|$Force"
}
'@
    $project = New-FixtureDirectory 'a separate Unity project'
    foreach ($folder in @('Assets', 'Packages', 'ProjectSettings')) { $null = New-FixtureDirectory "a separate Unity project/$folder" }
    Set-Content -LiteralPath (Join-Path $project 'Packages/manifest.json') -Value '{"dependencies":{"com.unity.pipeline":"file:local-pipeline"}}'
    $log = Join-Path $root 'unity-actions.log'
    $result = Invoke-FixtureMenu @('2', '', '1,2', '', $workspace, '', '2', $project, '', '1')
    Assert-Menu (-not $result.Error -and $result.Text -notmatch 'Install Unity CLI' -and $result.Text -match 'Approve Pipeline replacement') "Non-Windows Unity setup failed. $($result.Error)`n$($result.Text)"
    $actions = @(Get-Content -LiteralPath $log)
    Assert-Menu ($actions.Count -eq 1 -and $actions[0] -match '^exporter\|.*\|False\|False\|\|False$') 'Unity exporter should run once and preserve Pipeline by default.'

    $exporterTarget = New-FixtureDirectory 'a separate Unity project/Assets/Editor/AgentContext'
    Set-Content -LiteralPath (Join-Path $exporterTarget 'Fixture.cs') -Value 'custom exporter'
    $result = Invoke-FixtureMenu @('2', '', '1,2', '', $workspace, '', '2', $project, '', '', '2')
    Assert-Menu (-not $result.Error -and $result.Text -match 'Replace .*Fixture\.cs' -and @(Get-Content -LiteralPath $log).Count -eq 1) 'Declining exporter replacement still applied the batch.'

    $standard = New-FixtureDirectory 'local app data/Unity/bin'
    $standardCli = Join-Path $standard 'unity.exe'
    Set-Content -LiteralPath $standardCli -Value 'existing fixture CLI'
    $result = Invoke-FixtureMenu @('2', '', '1,2', '', $workspace, '3', '', '', '1') -StandardCliPath $standardCli
    Assert-Menu (-not $result.Error -and $result.Text -match 'Approve CLI replacement' -and @(Get-Content -LiteralPath $log).Count -eq 1) 'Declining CLI replacement invoked a dependency installer.'
    $result = Invoke-FixtureMenu @('2', '', '1,2', '', $workspace, '3', '2', '2', $project, '2', 'bad version', '1.0.1', '2', '1') -StandardCliPath $standardCli
    $actions = @(Get-Content -LiteralPath $log)
    Assert-Menu (-not $result.Error -and $result.Text -match 'exact SemVer' -and $actions.Count -eq 3 -and $actions[1] -eq 'install-cli' -and $actions[2] -match '\|True\|True\|1\.0\.1\|True$') "Approved Unity dependencies were not scheduled exactly once or did not receive the chosen version. $($result.Error)`n$($result.Text)"

    $shell = Get-AgentPowerShellPath
    $launch = [Diagnostics.ProcessStartInfo]::new($shell)
    $launch.RedirectStandardInput = $true
    $launch.RedirectStandardError = $true
    foreach ($argument in @('-NoProfile', '-NonInteractive', '-File', $installer)) { $launch.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($launch)
    try {
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(10000)) { $process.Kill(); throw 'Redirected installer waited for input.' }
        $stderr = $process.StandardError.ReadToEnd()
        Assert-Menu ($process.ExitCode -ne 0 -and $stderr -match 'interactive terminal' -and $stderr -match '-Name' -and $stderr -match '-Provider') "Redirected invocation exited $($process.ExitCode) without usage guidance: $stderr"
    } finally { $process.Dispose() }
    Write-Host 'Terminal installer menu regression suite passed.'
} finally {
    $env:CODEX_SKILL_MENU_FIXTURE = $previousFixture
    if ((Split-Path $root -Parent) -eq $tempRoot.TrimEnd([IO.Path]::DirectorySeparatorChar) -and (Test-Path -LiteralPath $root)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
