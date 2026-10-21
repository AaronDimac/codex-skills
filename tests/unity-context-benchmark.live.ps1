#requires -Version 7.6
#requires -PSEdition Core
<# Manual, billable smoke check: one real task pair against a disposable Editor project. #>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$EditorPath,
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+[abfp]\d+$')][string]$EditorVersion,
    [string]$CodexPath
)
$ErrorActionPreference='Stop'
if (-not $IsWindows) { throw 'Windows live benchmark smoke only.' }
$repository=Split-Path $PSScriptRoot
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('usc-benchmark-live-'+[guid]::NewGuid().ToString('N'))
$reportDirectory="$fixture-results"
$process=$null
foreach ($directory in @('Assets/Editor','Packages','ProjectSettings')) { [void][IO.Directory]::CreateDirectory((Join-Path $fixture $directory)) }
[IO.File]::WriteAllText((Join-Path $fixture 'Packages/manifest.json'),'{"dependencies":{}}')
[IO.File]::WriteAllText((Join-Path $fixture 'ProjectSettings/ProjectVersion.txt'),"m_EditorVersion: $EditorVersion`n")
[IO.File]::WriteAllText((Join-Path $fixture '.gitignore'),"Library/`nTemp/`nLogs/`nobj/`nUserSettings/`neditor.log`nfixture-*.txt`nsmoke-manifest.json`n")
[IO.File]::WriteAllText((Join-Path $fixture 'Assets/BenchmarkFixture.cs'),@'
using UnityEngine;
using UnityEngine.Events;
public class BenchmarkFixture : MonoBehaviour {
    public int count = 7;
    public GameObject target;
    public UnityEvent clicked = new UnityEvent();
    public void Ping() { }
}
'@)
[IO.File]::WriteAllText((Join-Path $fixture 'Assets/Editor/BenchmarkSetup.cs'),@'
using System.IO;
using UnityEditor;
using UnityEditor.Events;
using UnityEditor.SceneManagement;
using UnityEngine;
public static class BenchmarkSetup {
    public static void Run() {
        var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene);
        var root = new GameObject("Root");
        var child = new GameObject("Child");
        child.transform.SetParent(root.transform);
        var component = child.AddComponent<BenchmarkFixture>();
        component.target = root;
        UnityEventTools.AddPersistentListener(component.clicked, component.Ping);
        EditorSceneManager.SaveScene(scene, "Assets/Benchmark.unity");
        AssetDatabase.SaveAssets();
        File.WriteAllText("fixture-ready.txt", "ready");
        EditorApplication.update += () => {
            if (File.Exists("fixture-stop.txt")) EditorApplication.Exit(0);
        };
    }
}
'@)
& git -C $fixture init -q
& (Join-Path $repository 'scripts/install-agent-skill.ps1') -Name unity-scene-context -Provider Agents -Scope Workspace -RepoRoot $fixture
$installed=Join-Path $fixture '.agents/skills/unity-scene-context/scripts'
& (Join-Path $installed 'install-project.ps1') -UnityProjectRoot $fixture -WaitForReadySeconds 1
try {
    $start=[Diagnostics.ProcessStartInfo]::new((Resolve-Path -LiteralPath $EditorPath).Path)
    $start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
    $start.WorkingDirectory=$fixture
    foreach ($argument in @('-batchmode','-nographics','-projectPath',$fixture,'-executeMethod','BenchmarkSetup.Run','-logFile',(Join-Path $fixture 'editor.log'))) { $start.ArgumentList.Add($argument) }
    $process=[Diagnostics.Process]::Start($start)
    $deadline=[DateTime]::UtcNow.AddMinutes(4)
    while (-not (Test-Path -LiteralPath (Join-Path $fixture 'fixture-ready.txt'))) {
        if ($process.HasExited) { throw "Fixture Editor exited; inspect $fixture/editor.log" }
        if ([DateTime]::UtcNow -gt $deadline) { throw "Fixture Editor setup timed out; inspect $fixture/editor.log" }
        Start-Sleep -Milliseconds 250
    }
    & git -C $fixture -c core.autocrlf=false -c user.name=Fixture -c user.email=fixture@invalid add .
    & git -C $fixture -c user.name=Fixture -c user.email=fixture@invalid commit -qm 'Disposable benchmark fixture'
    Import-Module (Join-Path $installed 'unity-context-benchmark.psm1') -Force -DisableNameChecking
    $manifest=New-BenchmarkManifest $fixture 1
    $manifest.tasks=@($manifest.tasks | Where-Object category -eq 'scalar')
    if ($manifest.tasks.Count -ne 1) { throw 'Live fixture did not produce its expected scalar task.' }
    $manifestPath=Join-Path $fixture 'smoke-manifest.json';Write-BenchmarkJson $manifestPath $manifest
    $arguments=@('-NoProfile','-File',(Join-Path $installed 'invoke-unity-context-benchmark.ps1'),'-UnityProjectRoot',$fixture,'-ManifestPath',$manifestPath,'-OutputDirectory',$reportDirectory,'-Repeats','1','-TimeoutSeconds','120')
    if ($CodexPath) { $arguments+=@('-CodexPath',$CodexPath) }
    & (Get-Process -Id $PID).Path @arguments
    if ($LASTEXITCODE -ne 0) { throw "Live benchmark failed; inspect $reportDirectory/report.md" }
    $report=Get-Content -LiteralPath (Join-Path $reportDirectory 'report.json') -Raw | ConvertFrom-Json
    if ($report.runs.Count -ne 2 -or $report.pairs.Count -ne 1) { throw 'Live benchmark did not produce one complete pair.' }
    Write-Host "Live benchmark smoke passed. Retained fixture: $fixture. Report: $reportDirectory/report.md"
} finally {
    if ($process) {
        [IO.File]::WriteAllText((Join-Path $fixture 'fixture-stop.txt'),'stop')
        if (-not $process.WaitForExit(10000)) { $process.Kill($true);$process.WaitForExit() }
        $process.Dispose()
    }
}
