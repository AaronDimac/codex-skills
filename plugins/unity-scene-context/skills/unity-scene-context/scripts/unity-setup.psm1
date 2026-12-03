#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -DisableNameChecking

function Get-SceneSetupCli {
    param([string]$UnityCliPath, [string]$Project=(Get-Location).Path, [switch]$CheckCommands, [switch]$IncludeStandardInstallation)
    $contract = Get-SceneCliContract
    $state = [ordered]@{path=$null;version=$null;classification='unavailable';state='missing';action='install';message='Unity CLI is not installed.';executableHash=$null}
    try {
        $paths = @(if ($UnityCliPath) { @($UnityCliPath) } else {
            @(Get-Command $(if ($IsWindows) {'unity.exe'} else {'unity'}) -CommandType Application -All -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -Unique)
        })
        if ($IncludeStandardInstallation -and -not $UnityCliPath -and $IsWindows) {
            $standard = Join-Path $env:LOCALAPPDATA 'Unity/bin/unity.exe'
            if ((Test-Path -LiteralPath $standard -PathType Leaf) -and $standard -notin $paths) { $paths += $standard }
        }
        if ($paths.Count -gt 1) { throw "Multiple Unity CLI executables found. Locate the intended executable: $($paths -join ', ')" }
        if (-not $paths.Count) { return [pscustomobject]$state }
        $state.path = [IO.Path]::GetFullPath($paths[0])
        $state.executableHash = (Get-FileHash -LiteralPath $state.path -Algorithm SHA256).Hash
        $run = Invoke-SceneCliProcess $state.path @('--version') $Project
        if ($run.ExitCode -ne 0 -or -not $run.Text.Trim()) { throw 'Unity CLI version check failed. Check executable access and retry.' }
        $state.version = $run.Text.Trim()
        $state.classification = Get-SceneCliVersionClass $state.version $contract
        if ($state.classification -eq 'unsupported') {
            $state.state='incompatible'; $state.action='resolve'; $state.message='The CLI version is outside the supported policy.'
            return [pscustomobject]$state
        }
        $comparison = Compare-SceneCliVersion $state.version $contract.requiredVersion
        # Probe the target version when keeping it or verifying a completed installation.
        if ($CheckCommands -and $comparison -eq 0) {
            $cli = [pscustomobject]@{Path=$state.path;Version=$state.version;Operations=@{};OperationStates=@{};Warnings=@();ManifestPaths=$null}
            foreach ($operation in @('diff','status','commands')) {
                if (-not (Test-SceneCliOperation $cli $operation $Project)) { throw ($cli.Warnings -join ' ') }
            }
        }
        $state.state=if ($comparison -lt 0) {'outdated'} elseif ($comparison -eq 0) {'current'} else {'newer'}
        $state.action=if ($comparison -lt 0) {'update'} elseif ($comparison -gt 0) {'replace'} else {'keep'}
        $state.message=if ($comparison -gt 0) {"Switch to supported stable Unity CLI $($contract.requiredVersion) with your approval."} elseif ($comparison -lt 0) {"Update to supported stable Unity CLI $($contract.requiredVersion)."} else {'The supported Unity CLI version is installed.'}
    } catch { $state.state='undetectable'; $state.action='resolve'; $state.message=$_.Exception.Message }
    [pscustomobject]$state
}

function Install-SceneSetupCli {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not $IsWindows) { throw 'Automatic Unity CLI installation is Windows-only.' }
    $contract = Get-SceneCliContract
    if (-not $PSCmdlet.ShouldProcess('User-global Unity CLI', "Install $($contract.requiredVersion) using the official installer")) { return }
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('unity-cli-installer-' + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        Invoke-WebRequest -Uri $contract.officialInstallerUrl -OutFile $temporary
        $expectedHash = $contract.officialInstallerSha256
        if ($expectedHash -notmatch '^[0-9a-f]{64}$' -or (Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash -ne $expectedHash) {
            throw 'Unity CLI installer SHA-256 verification failed. Install Unity CLI manually from https://docs.unity.com/en-us/unity-cli/use-unity-cli, then retry setup.'
        }
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $temporary, '-Target', $contract.requiredVersion, '-Channel', $contract.requiredChannel)
        $run = Invoke-SceneCliProcess (Get-AgentPowerShellPath) $arguments (Get-Location).Path -TimeoutMilliseconds 600000 -Environment @{ UNITY_CLI_SKIP_SETUP = '1' }
        foreach ($output in @($run.Text, $run.Error)) { if ($output) { Write-Host $output.TrimEnd() } }
        if ($run.ExitCode) { throw "Unity CLI installer exited with code $($run.ExitCode). Check network and access permissions. Elevation is not assumed." }
        $path = Join-Path $env:LOCALAPPDATA 'Unity/bin/unity.exe'
        $state = Get-SceneSetupCli -UnityCliPath $path -CheckCommands
        if ($state.state -ne 'current') { throw "Unity CLI installation could not be verified: $($state.message)" }
        return $path
    } finally { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
}

function Get-SceneSetupPipeline {
    param([string]$Project)
    $spec = (Get-SceneCliContract).pipelineInstallation
    $result = [ordered]@{state='missing';action='install';version=$null;target=$spec.recommendedVersion;message='Pipeline is not installed.'}
    try {
        $versionText = Get-Content -Raw -LiteralPath (Join-Path $Project 'ProjectSettings/ProjectVersion.txt')
        $editor = [regex]::Match($versionText, '(?m)^m_EditorVersion: (\d+)\.')
        if (-not $editor.Success) { throw 'Cannot determine the Unity Editor version.' }
        if ([long]$editor.Groups[1].Value -lt 6000) { $result.state='incompatible';$result.action='resolve';$result.message='Pipeline requires Unity 6+. Use core setup in Advanced Setup.';return [pscustomobject]$result }
        $manifest = Get-Content -Raw -LiteralPath (Join-Path $Project 'Packages/manifest.json') | ConvertFrom-Json -AsHashtable
        if ($manifest.dependencies -isnot [Collections.IDictionary]) { throw 'Package manifest requires a dependencies object.' }
        if ($manifest.dependencies.Contains('com.unity.pipeline')) {
            $dependency = $manifest.dependencies['com.unity.pipeline']
            if ($dependency -isnot [string] -or [string]::IsNullOrWhiteSpace($dependency)) { throw 'Invalid Pipeline dependency; correct the package manifest and retry.' }
            $result.version=$dependency
            try { $comparison=Compare-SceneCliVersion $dependency $spec.recommendedVersion } catch {
                $result.state='custom';$result.action='replace';$result.message="Switch the custom Pipeline source to supported stable Unity Pipeline $($result.target) with your approval.";return [pscustomobject]$result
            }
            $result.state=if ($comparison -lt 0) {'outdated'} elseif ($comparison -eq 0) {'current'} else {'newer'}
            $result.action=if ($comparison -lt 0) {'update'} elseif ($comparison -gt 0) {'replace'} else {'keep'}
            $result.message=if ($comparison -gt 0) {"Switch to supported stable Unity Pipeline $($result.target) with your approval."} elseif ($comparison -lt 0) {"Update to supported stable Unity Pipeline $($result.target)."} else {'Package declaration found; Editor activation must be verified separately.'}
        }
    } catch { $result.state='undetectable';$result.action='resolve';$result.message=$_.Exception.Message }
    [pscustomobject]$result
}

Export-ModuleMember -Function Get-SceneSetupCli, Install-SceneSetupCli, Get-SceneSetupPipeline
