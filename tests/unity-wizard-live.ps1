#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param([Parameter(Mandatory)][string]$EditorPath, [Parameter(Mandatory)][string]$EditorVersion)
$ErrorActionPreference='Stop'
$scripts=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
Import-Module (Join-Path $scripts 'unity-cli-support.psm1') -DisableNameChecking
Import-Module (Join-Path $scripts 'unity-setup.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $scripts 'unity-pipeline-install.psm1') -Force -DisableNameChecking
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('unity-wizard-live-'+[guid]::NewGuid().ToString('N'))
$process=$null
try {
    New-Item -ItemType Directory -Path "$fixture/Assets","$fixture/Packages","$fixture/ProjectSettings" -Force | Out-Null
    [IO.File]::WriteAllText("$fixture/Packages/manifest.json",'{"dependencies":{}}')
    [IO.File]::WriteAllText("$fixture/ProjectSettings/ProjectVersion.txt","m_EditorVersion: $EditorVersion")
    $cli=Get-SceneSetupCli -CheckCommands
    if($cli.state -notin @('current','newer')){throw "CLI health failed: $($cli.message)"}
    $target=(Get-SceneCliContract).pipelineInstallation.recommendedVersion
    $install=Invoke-ScenePipelineInstall -Project $fixture -InstallUnityPipeline -UnityPipelineVersion $target -UnityCliPath $cli.path
    if($install.state -ne 'installed'){throw "Exact Pipeline installation failed: $($install.message)"}
    $before=Get-FileHash "$fixture/Packages/manifest.json"
    $repeat=Invoke-ScenePipelineInstall -Project $fixture -InstallUnityPipeline -UnityPipelineVersion $target -UnityCliPath $cli.path
    if($repeat.state -ne 'retained' -or (Get-FileHash "$fixture/Packages/manifest.json").Hash -ne $before.Hash){throw 'Repeated package installation changed the manifest.'}
    & (Join-Path $scripts 'install-project.ps1') -UnityProjectRoot $fixture -WaitForReadySeconds 1
    Import-Module (Join-Path $scripts 'unity-cli-support.psm1') -DisableNameChecking
    $start=[Diagnostics.ProcessStartInfo]::new($EditorPath)
    $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.WindowStyle='Hidden'
    foreach($arg in @('-batchmode','-nographics','-projectPath',$fixture,'-logFile',"$fixture/editor.log")){$start.ArgumentList.Add($arg)}
    $process=[Diagnostics.Process]::Start($start)
    $deadline=[DateTime]::UtcNow.AddMinutes(4)
    do {
        if($process.HasExited){throw "Fixture Editor exited. Inspect $fixture/editor.log"}
        Start-Sleep -Seconds 2
        $status=Invoke-SceneCliDiagnostics -Root $fixture -UnityCliPath $cli.path -ExpectedEditorProcessId $process.Id -TimeoutSeconds 5
    } until (($status.ready -and $status.pipelineVisible) -or [DateTime]::UtcNow -ge $deadline)
    if(-not $status.ready -or -not $status.pipelineVisible){throw "Pipeline activation failed: $($status.errors -join '; '). Log: $fixture/editor.log"}
    $result=& (Join-Path $scripts 'invoke-agent-context.ps1') -UnityProjectRoot $fixture -Operation editorStatus -TimeoutSeconds 10
    if(-not $result.success){throw 'Live exporter verification failed.'}
    $lock=Get-Content -Raw "$fixture/Packages/packages-lock.json" | ConvertFrom-Json -AsHashtable
    if($lock.dependencies['com.unity.pipeline'].version -ne $target){throw 'Resolved Pipeline version does not match the target.'}
    $request=@{schemaVersion=2;skills=@('unity-scene-context');providers=@('Agents');scope='Workspace';repoRoot=$fixture;unityProjectRoot=$fixture;codexRoute='portable';setupMode='advanced';setupProject=$true;manageUnityCli=$true;manageUnityPipeline=$true;unityCliPath=$cli.path}
    $requestPath=Join-Path $fixture 'verify-request.json';$request | ConvertTo-Json | Set-Content -LiteralPath $requestPath
    $adapter=Join-Path $PSScriptRoot '../scripts/invoke-skill-installer.ps1'
    $records=@(& (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File $adapter -Action verify -RequestPath $requestPath | ForEach-Object {$_ | ConvertFrom-Json})
    $final=@($records | Where-Object type -eq result)[0].data
    $projectResult=@($final.operations | Where-Object { $_.destination -eq "$fixture/Assets/Editor/AgentContext" -or $_.destination -eq (Join-Path $fixture 'Assets/Editor/AgentContext') })
    if($projectResult.Count -ne 1 -or $projectResult[0].verification.status -ne 'ready'){throw "Wizard adapter did not verify live setup: $($final | ConvertTo-Json -Depth 8 -Compress)"}
    Write-Host "Live wizard qualification passed: CLI $($cli.version), Pipeline $target, Unity $EditorVersion, exact-project PID, exporter status and no-op package repetition."
} finally {
    if($process -and -not $process.HasExited){$process.Kill($true);$process.WaitForExit()}
    # Keep logs for a failed qualification; all paths belong to this disposable fixture.
    Write-Host "Disposable fixture and logs: $fixture"
}
