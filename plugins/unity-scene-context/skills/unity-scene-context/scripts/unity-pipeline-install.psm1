#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference = 'Stop'

function Invoke-ScenePipelineProcess {
    param([string]$Path, [string[]]$Arguments, [string]$Project, [int]$TimeoutMilliseconds, [int]$MaxBytes)
    # Keep the wait in PowerShell so cancellation unwinds finally immediately, even during network installs.
    if (-not ('AgentPipeline.BoundedOutput' -as [type])) {
        Add-Type -TypeDefinition @'
using System.IO;
using System.Text;
using System.Threading.Tasks;
namespace AgentPipeline {
 public static class BoundedOutput {
  public static async Task<string> Read(Stream stream, int budget) {
   using (var output = new MemoryStream()) {
    var buffer = new byte[8192]; int count;
    while ((count = await stream.ReadAsync(buffer, 0, buffer.Length)) > 0) {
     if (output.Length + count > budget) throw new InvalidDataException("CLI output byte budget exhausted");
     output.Write(buffer, 0, count);
    }
    return Encoding.UTF8.GetString(output.ToArray());
   }
  }
 }
}
'@
    }
    $start = [Diagnostics.ProcessStartInfo]::new($Path)
    $start.WorkingDirectory = $Project
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    # Some Windows environments expose both PATH and Path; normalize before adding suppression flags.
    try { $variables = $start.EnvironmentVariables } catch {
        $variables = $start.EnvironmentVariables
        $variables.Clear()
        foreach ($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()) { $variables[$entry.Key] = $entry.Value }
    }
    foreach ($key in @('UNITY_NO_CLI_INVOKED_TELEMETRY', 'UNITY_NO_UPDATE_CHECK', 'UNITY_NO_CRASH_REPORT')) { $variables[$key] = '1' }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $start
    $started = $false
    try {
        $started = $process.Start()
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $output = [AgentPipeline.BoundedOutput]::Read($process.StandardOutput.BaseStream, $MaxBytes)
        $errorOutput = [AgentPipeline.BoundedOutput]::Read($process.StandardError.BaseStream, $MaxBytes)
        while (-not $process.HasExited -or -not $output.IsCompleted -or -not $errorOutput.IsCompleted) {
            if ($output.IsFaulted) { throw $output.Exception.GetBaseException() }
            if ($errorOutput.IsFaulted) { throw $errorOutput.Exception.GetBaseException() }
            if ($watch.ElapsedMilliseconds -ge $TimeoutMilliseconds) { throw 'CLI process deadline exhausted' }
            Start-Sleep -Milliseconds 10
        }
        [pscustomobject]@{ ExitCode=$process.ExitCode; Text=$output.GetAwaiter().GetResult(); Error=$errorOutput.GetAwaiter().GetResult() }
    } finally {
        if ($started -and -not $process.HasExited) { $process.Kill($true); [void]$process.WaitForExit(1000) }
        $process.Dispose()
    }
}

function Assert-ScenePipelineArguments {
    param([bool]$InstallUnityPipeline, [bool]$ReplaceUnityPipeline, [string]$UnityPipelineVersion, [bool]$VersionSpecified)
    if (($ReplaceUnityPipeline -or $VersionSpecified) -and -not $InstallUnityPipeline) {
        throw '-ReplaceUnityPipeline and -UnityPipelineVersion require -InstallUnityPipeline.'
    }
    if ($VersionSpecified) {
        $semver = '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$'
        $match = [regex]::Match($UnityPipelineVersion, $semver)
        if (-not $match.Success -or @($match.Groups[4].Value.Split('.') | Where-Object { $_ -match '^0[0-9]+$' }).Count) {
            throw '-UnityPipelineVersion must be an exact SemVer package version such as 1.0.1. Omit it to resolve the latest version.'
        }
    }
}

function Get-ScenePipelineDependency([string]$Project) {
    $manifest = Get-Content -Raw -LiteralPath (Join-Path $Project 'Packages/manifest.json') | ConvertFrom-Json -AsHashtable
    if ($manifest -isnot [System.Collections.IDictionary] -or $manifest.dependencies -isnot [System.Collections.IDictionary]) {
        throw 'Packages/manifest.json must contain a dependencies object.'
    }
    if ($manifest.dependencies.Contains('com.unity.pipeline')) {
        $dependency = $manifest.dependencies['com.unity.pipeline']
        if ($dependency -isnot [string] -or [string]::IsNullOrWhiteSpace($dependency)) { throw 'Invalid com.unity.pipeline dependency; the manifest was left untouched.' }
        return $dependency
    }
    return $null
}

function Invoke-ScenePipelineInstall {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Project,
        [switch]$InstallUnityPipeline,
        [switch]$ReplaceUnityPipeline,
        [string]$UnityPipelineVersion,
        [string]$UnityCliPath
    )
    $result = [ordered]@{ state='notRequested'; requestedTarget=if ($UnityPipelineVersion) { $UnityPipelineVersion } else { 'latest' }; previousDependency=$null; observedDependency=$null; activation='notVerified'; message=$null }
    if (-not $InstallUnityPipeline) { return [pscustomobject]$result }
    try {
        $before = Get-ScenePipelineDependency $Project
        $result.previousDependency = $before
        $result.observedDependency = $before
        if ($before -and -not $ReplaceUnityPipeline) {
            $result.state = 'retained'
            Write-Host "Retained com.unity.pipeline dependency '$before'. Use -InstallUnityPipeline -ReplaceUnityPipeline to replace it; -Force does not replace packages."
            return [pscustomobject]$result
        }
        $versionText = Get-Content -Raw -LiteralPath (Join-Path $Project 'ProjectSettings/ProjectVersion.txt')
        $editorVersion = [regex]::Match($versionText, '(?m)^m_EditorVersion: ([0-9]+)\.')
        if (-not $editorVersion.Success -or [long]$editorVersion.Groups[1].Value -lt 6000) { throw 'Pipeline requires a Unity 6.0 or newer project.' }
        $skillEffect = 'Unity CLI may install or update the unity-pipeline skill in agent clients if it lacks the --no-skill option.'
        if (-not $PSCmdlet.ShouldProcess($Project, "Install com.unity.pipeline ($($result.requestedTarget)) and update the package manifest. $skillEffect")) {
            $result.state = 'preview'
            return [pscustomobject]$result
        }
        Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -Force -DisableNameChecking
        $spec = (Get-SceneCliContract).pipelineInstallation
        $cli = New-SceneCliState -Root $Project -UnityCliPath $UnityCliPath
        if (-not $cli.Path) { throw "Unity CLI is unavailable or unsupported. Use -UnityCliPath, or explicitly install it through the portable installer's -InstallUnityCli option. $($cli.Warnings -join ' ')" }
        $help = Invoke-SceneCliProcess $cli.Path (@($spec.command) + @('--help')) $Project
        if ($help.ExitCode -ne 0 -or $help.Text -notmatch '(?m)^Usage: unity pipeline install(?: |\[)' ) { throw 'This CLI does not expose pipeline install.' }
        foreach ($flag in @($spec.flags)) {
            if ($help.Text -notmatch ([regex]::Escape($flag) + '(?:[ ,=<\r\n]|$)')) { throw "Pipeline install does not support required flag $flag." }
        }
        $versionFlag = $spec.versionFlags | Where-Object { $help.Text -match ([regex]::Escape($_) + '(?:[ ,=<\r\n]|$)') } | Select-Object -First 1
        if (-not $versionFlag) { throw 'Pipeline install does not expose an exact-version flag.' }
        $arguments = @($spec.command) + @('--project-path', $Project, '--format', 'json', '--non-interactive')
        if ($UnityPipelineVersion) { $arguments += @($versionFlag, $UnityPipelineVersion) }
        elseif ($ReplaceUnityPipeline) { $arguments += '--force' }
        if ($help.Text -match '(?m)^\s*--no-skill(?:[\s,]|$)') { $arguments += '--no-skill' }
        else { Write-Host $skillEffect }
        $run = Invoke-ScenePipelineProcess $cli.Path $arguments $Project -TimeoutMilliseconds $spec.timeoutMilliseconds -MaxBytes $spec.maxOutputBytes
        $envelope = $run.Text | ConvertFrom-Json
        if ($run.ExitCode -ne 0 -or $envelope.success -isnot [bool] -or -not $envelope.success -or @($envelope.errors | Where-Object { $null -ne $_ }).Count) {
            if ($run.ExitCode -eq 6 -and 'PIPELINE_EDITOR_UNSUPPORTED' -in @($envelope.errors.code)) {
                throw 'Unity Pipeline cannot start on Unity 6000.5.0 through 6000.5.2. Update the Editor to 6000.5.3f1 or later and retry.'
            }
            throw "Pipeline install failed or returned an incompatible response (exit $($run.ExitCode)); inspect Unity CLI diagnostics before retrying."
        }
        $after = Get-ScenePipelineDependency $Project
        $result.observedDependency = $after
        if (-not $after -or ($UnityPipelineVersion -and $after -cne $UnityPipelineVersion)) { throw 'Pipeline install did not produce the requested manifest dependency.' }
        # A registry install must resolve to a concrete version, never a moving alias or custom source.
        [void](Compare-SceneCliVersion $after $after)
        $result.state = 'installed'
        Write-Host "Installed com.unity.pipeline $after. Editor activation is not yet verified. Focus Unity to refresh packages; compilation or domain reload may be pending."
    } catch {
        $result.state = 'failed'
        $message = $_.Exception.Message
        $result.message = $message.Substring(0, [Math]::Min(1000, $message.Length))
        try { $result.observedDependency = Get-ScenePipelineDependency $Project } catch { }
        Write-Warning "Optional Pipeline installation did not complete: $($result.message) Core installation continues. Check Packages/manifest.json and Unity Package Manager before retrying this installer with -InstallUnityPipeline; add -ReplaceUnityPipeline only to replace an existing dependency. No automatic retry was attempted."
    }
    return [pscustomobject]$result
}

Export-ModuleMember -Function Assert-ScenePipelineArguments, Invoke-ScenePipelineInstall
