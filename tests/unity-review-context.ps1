#requires -Version 7.6
#requires -PSEdition Core
param([string]$UnityCliPath, [string]$BenchmarkOutput)

$ErrorActionPreference = 'Stop'
$helpers = Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
$root = Join-Path ([IO.Path]::GetTempPath()) ('unity-review-tests-' + [guid]::NewGuid().ToString('N'))
$project = Join-Path $root 'Game'
$guid = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
$prefabGuid = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
$unknownGuid = 'cccccccccccccccccccccccccccccccc'
$assertions = 0
$git = (Get-Command git -CommandType Application | Select-Object -First 1).Source

function Check($Value, [string]$Message) {
    $script:assertions++
    if (-not $Value) { throw $Message }
}
function Git([string[]]$Arguments) {
    & $git -C $root -c "core.hooksPath=$root/no-hooks" @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed: $($Arguments -join ' ')" }
}
function Write-ProjectFile([string]$Path, [string]$Value) {
    [IO.File]::WriteAllText((Join-Path $project $Path), $Value)
}
function Invoke-ReviewHelper([string]$Name, [hashtable]$Parameters, [string]$Cli = $UnityCliPath) {
    if (-not $Cli) { $Cli = Join-Path $root 'missing-unity-cli' }
    $text = & (Join-Path $helpers "invoke-unity-$Name.ps1") -UnityProjectRoot $project -UnityCliPath $Cli @Parameters
    $script:lastResult = [string]$text
    $text | ConvertFrom-Json
}

try {
    New-Item -ItemType Directory -Path "$project/Assets","$project/ProjectSettings","$project/Packages","$root/Sibling/Assets" -Force | Out-Null
    Git @('init','-q','-b','main')
    Git @('config','user.name','Unity Review Tests')
    Git @('config','user.email','fixture@example.invalid')
    Git @('config','core.autocrlf','false')
    Write-ProjectFile 'Packages/manifest.json' '{"dependencies":{}}'
    Write-ProjectFile 'ProjectSettings/ProjectVersion.txt' 'm_EditorVersion: 6000.0.67f1'
    $asset = "%YAML 1.1`n%TAG !u! tag:unity3d.com,2011:`n--- !u!114 &10`nMonoBehaviour:`n  m_Name: Receiver`n  value: 1`n"
    $scene = @"
%YAML 1.1
%TAG !u! tag:unity3d.com,2011:
--- !u!114 &1
MonoBehaviour:
  m_Name: Controller
  unknown: {fileID: 10, guid: $unknownGuid, type: 3}
  onSelect:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 9007199254740993, guid: $guid, type: 3}
        m_MethodName: Select
        m_Mode: 1
        m_CallState: 2
--- !u!1001 &2
PrefabInstance:
  m_SourcePrefab: {fileID: 100100000, guid: $prefabGuid, type: 3}
  m_Modification:
    m_Modifications:
    - target: {fileID: 10, guid: $prefabGuid, type: 3}
      propertyPath: material
      value: ''
      objectReference: {fileID: 10, guid: $guid, type: 3}
"@
    for ($i = 100; $i -lt 180; $i++) {
        $scene += "`n--- !u!114 &$i`nMonoBehaviour:`n  m_Name: Unrelated component $i`n  radius: 0.125`n  center: {x: 1.25, y: 0.5, z: -0.125}`n"
    }
    $scenePath = 'Assets/ZInteraction.unity'
    Write-ProjectFile $scenePath $scene
    Write-ProjectFile 'Assets/OtherScene.unity' ($scene.Replace('Controller','OtherController'))
    Write-ProjectFile 'Assets/AOther.asset' $asset
    Write-ProjectFile 'Assets/AOther.asset.meta' ('guid: ' + ('d' * 32) + "`n")
    Write-ProjectFile 'Assets/OldReceiver.asset' $asset
    Write-ProjectFile 'Assets/OldReceiver.asset.meta' "fileFormatVersion: 2`nguid: $guid`n"
    Write-ProjectFile 'Assets/Shared.prefab' $asset
    Write-ProjectFile 'Assets/Shared.prefab.meta' "fileFormatVersion: 2`nguid: $prefabGuid`n"
    $focusedPath='Assets/Focused.prefab'
    $nestedGuid='ffffffffffffffffffffffffffffffff'
    $focusedPrefab=@"
--- !u!1 &11
GameObject:
  m_Name: Start Button
--- !u!1 &12
GameObject:
  m_Name: Start Button
--- !u!1 &13
GameObject:
  m_Name: Receiver owner
--- !u!114 &21
MonoBehaviour:
  m_GameObject: {fileID: 11}
  onClick:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 23}
        m_MethodName: Select
        m_Mode: 01
        m_CallState: 2
      - m_Target: {fileID: 999}
        m_MethodName: Select
        m_Mode: 1
        m_CallState: 2
--- !u!114 &22
MonoBehaviour:
  m_GameObject: {fileID: 12}
  onClick:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 9007199254740993, guid: $guid}
        m_MethodName: Select
        m_Mode: 1
        m_CallState: 2
--- !u!114 &23
MonoBehaviour:
  m_GameObject: {fileID: 13}
  m_Script: {fileID: 11500000, guid: $guid}
--- !u!1001 &31
PrefabInstance:
  m_SourcePrefab: {fileID: 100100000, guid: $nestedGuid}
  m_Modification:
    m_Modifications:
    - target: {fileID: 23, guid: $guid}
      propertyPath: m_Name
--- !u!4 &32 stripped
Transform:
  m_CorrespondingSourceObject: {fileID: 41, guid: $prefabGuid}
--- !u!1001 &33 stripped
PrefabInstance:
  m_SourcePrefab: {fileID: 100100000, guid: $prefabGuid}
"@
    Write-ProjectFile $focusedPath $focusedPrefab
    Write-ProjectFile 'Assets/Nested.prefab' "--- !u!1001 &41`nPrefabInstance:`n  m_SourcePrefab: {fileID: 100100000, guid: $prefabGuid}`n"
    Write-ProjectFile 'Assets/Nested.prefab.meta' "guid: $nestedGuid`n"
    [IO.File]::WriteAllText("$root/Sibling/Assets/Unrelated.asset", $asset)
    Git @('add','.')
    Git @('commit','-qm','base')
    $base = (Git @('rev-parse','HEAD')).Trim()
    Git @('switch','-qc','feature')
    Git @('mv','Game/Assets/OldReceiver.asset','Game/Assets/StagedReceiver.asset')
    Git @('mv','Game/Assets/OldReceiver.asset.meta','Game/Assets/StagedReceiver.asset.meta')
    $changedScene = $scene.Replace('9007199254740993','9007199254740994').Replace('propertyPath: material','propertyPath: materialVariant')
    Write-ProjectFile $scenePath $changedScene
    Write-ProjectFile 'Assets/AOther.asset' ($asset.Replace('value: 1','value: 2'))
    Write-ProjectFile 'Assets/AOther.asset.meta' ('guid: ' + ('e' * 32) + "`n")
    Write-ProjectFile 'Assets/Shared.prefab' ($asset.Replace('value: 1','value: 2'))
    [IO.File]::WriteAllText("$root/Sibling/Assets/Unrelated.asset", $asset.Replace('value: 1','value: 2'))
    Git @('add','.')
    Move-Item -LiteralPath "$project/Assets/StagedReceiver.asset" -Destination "$project/Assets/DiskReceiver.asset"
    Move-Item -LiteralPath "$project/Assets/StagedReceiver.asset.meta" -Destination "$project/Assets/DiskReceiver.asset.meta"

    $query = '{"identities":["1","2"],"projections":["references","events","overrides"]}'
    $inspect = @{AssetPath=$scenePath; QueryJson=$query; ResolveReferences=$true}
    $index = Invoke-ReviewHelper 'asset-context' ($inspect + @{Source='Index'})
    $indexText = $lastResult
    Check ($index.success -and ($index.referenceTargets | Where-Object guid -eq $guid).path -ceq 'Assets/StagedReceiver.asset') "Staged reference uses staged metadata: $($index.referenceTargets | ConvertTo-Json -Compress)"
    Check (@($index.referenceTargets | Where-Object guid -eq $guid).Count -eq 1 -and ($index.referenceTargets | Where-Object guid -eq $unknownGuid).status -eq 'notFound') 'Reference targets deduplicate and preserve missing status'
    Check (($indexText -match '"fileID":"9007199254740994"') -and ($index.referenceTargets | Where-Object guid -eq $prefabGuid).path -eq 'Assets/Shared.prefab') 'Event and prefab override references retain their exact identities'
    $worktree = Invoke-ReviewHelper 'asset-context' $inspect
    Check (($worktree.referenceTargets | Where-Object guid -eq $guid).path -ceq 'Assets/DiskReceiver.asset') 'Working-tree lookup uses working-tree metadata'
    $old = Invoke-ReviewHelper 'asset-context' ($inspect + @{Source='Revision';Revision=$base})
    Check (($old.referenceTargets | Where-Object guid -eq $guid).path -ceq 'Assets/OldReceiver.asset') 'Committed lookup ignores staged and working-tree paths'
    $diff = Invoke-ReviewHelper 'vcs-diff' (@{AssetPath=$scenePath;Source='Index';ResolveReferences=$true;QueryJson=$query})
    Check ($diff.success -and ($diff.referenceTargets | Where-Object side -eq 'baseline').path -contains 'Assets/OldReceiver.asset' -and ($diff.referenceTargets | Where-Object side -eq 'candidate').path -contains 'Assets/StagedReceiver.asset') 'Diff resolves both sides independently'
    $plainIndex = Invoke-ReviewHelper 'asset-context' @{AssetPath=$scenePath;QueryJson=$query;Source='Index'}
    $plainText = $lastResult
    Check ('referenceTargets' -notin $plainIndex.PSObject.Properties.Name) 'Existing output remains unchanged without opt-in'

    $callbackQuery='{"callback":{"ownerName":"Start Button","method":"Select"}}'
    $callbackArgs=@{AssetPath=$focusedPath;QueryJson=$callbackQuery;ResolveReferences=$true}
    $callbacks=Invoke-ReviewHelper 'asset-context' $callbackArgs
    Check ($callbacks.success -and $callbacks.coverage -ceq 'complete' -and $callbacks.totalMatches -eq 3 -and $callbacks.matches.sourceOwner.fileID -contains '12') 'Duplicate GameObject names and methods remain distinct'
    $listener=$callbacks.matches[0]
    Check ($listener.sourceOwner.fileID -ceq '11' -and $listener.sourceComponentFileID -ceq '21' -and $listener.target.fileID -ceq '23' -and $listener.targetOwner.fileID -ceq '13' -and $listener.targetOwner.name -ceq 'Receiver owner' -and $listener.eventField -ceq 'onClick' -and $listener.listenerIndex -eq 0 -and $listener.method -ceq 'Select' -and $listener.mode -ceq '01' -and $listener.callState -ceq '2') "Exact callback and separate receiver ownership: $lastResult"
    Check ($callbacks.matches[1].target.resolution -ceq 'unresolved' -and $callbacks.matches[2].target.fileID -ceq '9007199254740993' -and $listener.targetScript.guid -ceq $guid) 'Raw unresolved and external IDs and receiver script are preserved'
    Check ($callbacks.referenceTargets.Count -eq 1 -and $callbacks.referenceTargets[0].path -ceq 'Assets/DiskReceiver.asset' -and $callbacks.source.kind -ceq 'worktree') 'Only selected external GUIDs resolve against the worktree'
    $selected=Invoke-ReviewHelper 'asset-context' @{AssetPath=$focusedPath;QueryJson='{"callback":{"ownerName":"Start Button","sourceFileID":"22"}}'}
    Check ($selected.totalMatches -eq 1 -and $selected.matches[0].sourceComponentFileID -ceq '22' -and -not $selected.referenceTargets) 'Owner and component filters intersect and resolution remains opt-in'
    $limitedCallback=Invoke-ReviewHelper 'asset-context' ($callbackArgs + @{MaxGroups=1})
    Check ($limitedCallback.coverage -ceq 'partial' -and $limitedCallback.totalMatches -eq 3 -and $limitedCallback.omissions.matches -eq 2 -and $limitedCallback.maxOutputBytes -eq 4096) 'Focused match count is exact with bounded output'
    $focusedIndex=Invoke-ReviewHelper 'asset-context' ($callbackArgs + @{Source='Index'})
    $focusedRevision=Invoke-ReviewHelper 'asset-context' ($callbackArgs + @{Source='Revision';Revision=$base})
    Check ($focusedIndex.referenceTargets[0].path -ceq 'Assets/StagedReceiver.asset' -and $focusedRevision.referenceTargets[0].path -ceq 'Assets/OldReceiver.asset' -and $focusedIndex.source.kind -ceq 'index' -and $focusedRevision.source.revision -ceq $base) 'Focused reference results honor staged and historical metadata'
    $prefab=Invoke-ReviewHelper 'asset-context' @{AssetPath=$focusedPath;QueryJson='{"prefabSources":{}}';ResolveReferences=$true}
    Check ($prefab.success -and $prefab.coverage -ceq 'complete' -and $prefab.totalMatches -eq 1 -and $prefab.matches[0].instanceFileID -ceq '31' -and $prefab.matches[0].sourcePrefab.fileID -ceq '100100000' -and $prefab.referenceTargets[0].path -ceq 'Assets/Nested.prefab' -and $prefab.referenceTargets.Count -eq 1) 'Only authored direct prefab edges are returned amid overrides and stripped records'
    $nested=Invoke-ReviewHelper 'asset-context' @{AssetPath=$prefab.referenceTargets[0].path;QueryJson='{"prefabSources":{"instanceFileID":"41","guid":"'+$prefabGuid+'"}}';ResolveReferences=$true}
    Check ($nested.totalMatches -eq 1 -and $nested.referenceTargets[0].path -ceq 'Assets/Shared.prefab') 'The next focused call verifies the nested prefab edge'
    $empty=Invoke-ReviewHelper 'asset-context' @{AssetPath=$focusedPath;QueryJson='{"prefabSources":{"instanceFileID":"33"}}'}
    Check ($empty.coverage -ceq 'complete' -and $empty.totalMatches -eq 0) 'Complete empty results only cover the selected authored records'
    $conflictingQuery=Invoke-ReviewHelper 'asset-context' @{AssetPath=$focusedPath;QueryJson='{"callback":{"sourceFileID":"21"},"prefabSources":{}}'}
    Check (-not $conflictingQuery.success -and $conflictingQuery.coverage -ceq 'incomplete') 'Mixed focused modes fail explicitly'
    Write-ProjectFile 'Assets/Budget.prefab' ($focusedPrefab.Replace('Receiver owner',('x'*2000)))
    $small=Invoke-ReviewHelper 'asset-context' @{AssetPath='Assets/Budget.prefab';QueryJson=$callbackQuery;MaxOutputBytes=2048}
    Check ($small.success -and $small.coverage -ceq 'partial' -and $small.totalMatches -eq 3 -and $small.omissions.matches -gt 0 -and [Text.Encoding]::UTF8.GetByteCount($lastResult) -le 2048) 'Byte budget omits whole focused matches while preserving provenance'
    $numericGuid='00000000000000000000000000000001'
    Write-ProjectFile 'Assets/Budget.prefab' ($focusedPrefab.Replace('Start Button','0001').Replace($nestedGuid,$numericGuid).Replace('fileID: 23}', 'fileID: +23}'))
    $numericOwner=Invoke-ReviewHelper 'asset-context' @{AssetPath='Assets/Budget.prefab';QueryJson='{"callback":{"ownerName":"0001","sourceFileID":"21"}}'}
    $numericEdge=Invoke-ReviewHelper 'asset-context' @{AssetPath='Assets/Budget.prefab';QueryJson='{"prefabSources":{"guid":"'+$numericGuid+'"}}'}
    Check ($numericOwner.matches[0].sourceOwner.name -ceq '0001' -and $numericOwner.matches[0].target.fileID -ceq '23' -and $numericOwner.matches[0].target.fileIDSpelling -ceq '+23' -and $numericOwner.matches[0].target.resolution -ceq 'local' -and $numericEdge.matches[0].sourcePrefab.guid -ceq $numericGuid) 'Numeric-looking names and GUIDs and exact reference spelling survive parsing'
    Remove-Item -LiteralPath "$project/Assets/Budget.prefab"

    Write-ProjectFile 'Assets/Duplicate.asset.meta' "fileFormatVersion: 2`nguid: $guid`n"
    Git @('add','Game/Assets/Duplicate.asset.meta')
    $duplicate = Invoke-ReviewHelper 'asset-context' ($inspect + @{Source='Index'})
    $duplicateTarget = $duplicate.referenceTargets | Where-Object guid -eq $guid
    Check ($duplicateTarget.status -eq 'ambiguous' -and -not $duplicateTarget.path -and $lastResult -match '"fileID":"9007199254740994"') 'Duplicate staged metadata remains ambiguous'
    $duplicateWorktree = Invoke-ReviewHelper 'asset-context' $inspect
    Check (($duplicateWorktree.referenceTargets | Where-Object guid -eq $guid).status -eq 'ambiguous') 'The first CLI match cannot hide duplicate working-tree metadata'
    $focusedDuplicate=Invoke-ReviewHelper 'asset-context' ($callbackArgs + @{Source='Index'})
    Check ($focusedDuplicate.referenceTargets[0].status -ceq 'ambiguous' -and -not $focusedDuplicate.referenceTargets[0].path -and $focusedDuplicate.matches[2].target.fileID -ceq '9007199254740993') 'Focused duplicate lookup retains exact IDs without assigning a path'
    Git @('rm','-q','-f','Game/Assets/Duplicate.asset.meta')
    Move-Item -LiteralPath "$project/Assets/DiskReceiver.asset" -Destination "$project/Assets/StagedReceiver.asset"
    Move-Item -LiteralPath "$project/Assets/DiskReceiver.asset.meta" -Destination "$project/Assets/StagedReceiver.asset.meta"
    Git @('commit','-qm','feature')
    $tip = (Git @('rev-parse','HEAD')).Trim()
    Git @('switch','-q','main')
    Write-ProjectFile 'Assets/MainOnly.asset' $asset
    Git @('add','Game/Assets/MainOnly.asset')
    Git @('commit','-qm','main diverged')
    Git @('switch','-q','feature')
    $indexPath = Join-Path $root '.git/index'
    $indexHash = (Get-FileHash -LiteralPath $indexPath).Hash
    $treeHash = (Get-FileHash -LiteralPath (Join-Path $project $scenePath)).Hash
    $refs = (Git @('show-ref')) -join "`n"

    $branchArgs = @{Source='Revision';FromRef='main';ToRef='HEAD';BranchReview=$true;IncludeAffected=$true}
    $branch = Invoke-ReviewHelper 'change-summary' $branchArgs
    Check ($branch.success -and $branch.fromRevision -ceq $base -and $branch.toRevision -ceq $tip) 'Branch review uses merge base, not the divergent base tip'
    Check ($branch.files.path -notcontains 'Assets/MainOnly.asset' -and -not ($branch.files.path -match 'Sibling')) 'Branch review stays in the selected Unity project'
    if ($UnityCliPath) {
        $sceneReasons = ($branch.branchReview.items | Where-Object path -eq $scenePath).reasons
        Check ($branch.branchReview.status -in @('available','partial') -and 'unityEvent' -in $sceneReasons -and 'prefabOverride' -in $sceneReasons -and 'reference' -in $sceneReasons) "CLI branch review recognizes selected scene changes: $($branch.branchReview | ConvertTo-Json -Depth 5 -Compress)"
        Check ('metaRisk' -in ($branch.branchReview.items | Where-Object path -eq 'Assets/AOther.asset.meta').reasons) "CLI identifies GUID replacement risk: $($branch.branchReview | ConvertTo-Json -Depth 5 -Compress)"
        Check ($branch.affected.status -eq 'available' -and $branch.affected.lowerBound -and $branch.affected.paths -contains 'Assets/OtherScene.unity') "CLI finds dependent scenes: $($branch.affected | ConvertTo-Json -Compress)"
        $limited = Invoke-ReviewHelper 'change-summary' ($branchArgs + @{MaxFiles=1;MaxOutputBytes=2048})
        Check ($limited.success -and $limited.files[0].path -ne 'Assets/AOther.asset' -and $limited.branchReview.omittedItems -gt 0 -and [Text.Encoding]::UTF8.GetByteCount($lastResult) -le 2048) 'Review priorities precede file cap and optional data is bounded'
        if ($BenchmarkOutput) {
            $reviewPreview = Invoke-ReviewHelper 'change-summary' @{Source='Revision';FromRef='main';ToRef=$tip;BranchReview=$true;MaxFiles=3}
            $reviewPreviewText = $lastResult
            Check ('unityEvent' -in ($reviewPreview.branchReview.items | Where-Object path -eq $scenePath).reasons) 'Bounded branch evidence answers the benchmark question'
            $null = Invoke-ReviewHelper 'change-summary' @{Source='Revision';FromRef=$base;ToRef=$tip}
            $branchWithoutReview = $lastResult
            $eventDiff = Invoke-ReviewHelper 'vcs-diff' @{AssetPath=$scenePath;Source='Revision';FromRef=$base;ToRef=$tip;QueryJson='{"projections":["events"]}'}
            $eventDiffText = $lastResult
            Check ($eventDiff.groups.properties.property -match 'm_PersistentCalls') 'Exact diff supplies branch benchmark truth'
        }
        Write-ProjectFile 'Assets/Shared.prefab' ($asset.Replace('value: 1','value: 3'))
        $dirty = Invoke-ReviewHelper 'change-summary' $branchArgs
        Check ($dirty.success -and $dirty.affected.status -eq 'unavailable' -and $dirty.affected.reason -match 'clean project') 'A dirty project invalidates committed impact only'
        $worktree = Invoke-ReviewHelper 'change-summary' @{Source='Worktree';IncludeAffected=$true}
        $impactText = $lastResult
        Check ($worktree.affected.status -eq 'available' -and $worktree.affected.paths -contains 'Assets/OtherScene.unity' -and $worktree.affected.paths -contains $scenePath) "Worktree impact includes both dependent scenes: $($worktree.affected | ConvertTo-Json -Compress)"
        if ($BenchmarkOutput) {
            $null = Invoke-ReviewHelper 'change-summary' @{Source='Worktree'}
            $impactWithoutGraph = $lastResult
            $sceneReferenceReads = @(foreach ($path in @($scenePath,'Assets/OtherScene.unity')) {
                $reference = Invoke-ReviewHelper 'asset-context' @{AssetPath=$path;QueryJson='{"identities":["2"],"fieldPaths":["m_SourcePrefab"]}'}
                Check ($reference.groups.properties.data.guid -eq $prefabGuid) 'Exact scene reference supplies impact benchmark truth'
                $lastResult
            })
        }
        Write-ProjectFile 'Assets/Shared.prefab' ($asset.Replace('value: 1','value: 2'))
    } else {
        Check ($branch.branchReview.status -eq 'unavailable' -and $branch.affected.status -eq 'unavailable') 'Without CLI, exact branch summary still works'
    }
    $stagedImpact = Invoke-ReviewHelper 'change-summary' @{Source='Index';IncludeAffected=$true}
    Check ($stagedImpact.success -and $stagedImpact.affected.status -eq 'unavailable') 'Staged-only impact fails closed'
    $historicalImpact = Invoke-ReviewHelper 'change-summary' (@{Source='Revision';FromRef='main';ToRef=$base;BranchReview=$true;IncludeAffected=$true})
    Check ($historicalImpact.success -and $historicalImpact.affected.status -eq 'unavailable') 'Historical impact fails closed'

    Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -Force
    $fixture = @'
using System;
using System.Linq;
using System.Text.Json;
class ReviewFixture {
 public static int Main(string[] args) {
  if (args[0] == "--version") { Console.Write("1.1.0"); return 0; }
  string command = args[1];
  if (args.Contains("--help")) {
   Console.Write("Usage: unity vcs " + command + " [options]\n--at <ref> --since <ref> --to <ref> --objects --project-path <path> --format <format> --non-interactive");
   return 0;
  }
  object data;
  if (command == "guid") {
   var items = args.Skip(2).TakeWhile(value => !value.StartsWith("--")).Select(guid => new {
    guid, status = guid.StartsWith("c") ? "package" : "present", resolvedPath = "Assets/Shared.prefab"
   }).ToArray();
   data = new { items, total = items.Length, partial = false };
  } else if (command == "summarize") {
   data = new { @base = "different", changes = Array.Empty<string>(), risks = Array.Empty<string>() };
  } else {
   data = new { lowerBound = false, affected = new[] { new { path = "../OtherProject/Fake.unity" } } };
  }
  Console.Write(JsonSerializer.Serialize(new { success = true, data }));
  return 0;
 }
}
'@
    $fake = Join-Path $root $(if ($IsWindows) { 'review-fixture.exe' } else { 'review-fixture' })
    New-FixtureExecutable -Source $fixture -OutputPath $fake
    $metadata = Invoke-ReviewHelper 'asset-context' ($inspect + @{Source='Revision';Revision=$base}) $fake
    $package = $metadata.referenceTargets | Where-Object guid -eq $unknownGuid
    Check ($package.status -eq 'package' -and -not $package.path) 'Package classification never substitutes a cache path for historical metadata'
    Check (($metadata.referenceTargets | Where-Object guid -eq $guid).path -ceq 'Assets/OldReceiver.asset') 'A CLI path with different metadata is rejected and resolved from the same revision'
    $malformed = Invoke-ReviewHelper 'change-summary' $branchArgs $fake
    Check ($malformed.success -and $malformed.branchReview.status -eq 'unavailable' -and $malformed.affected.status -eq 'unavailable' -and $malformed.totalFiles -eq $branch.totalFiles) 'Malformed optional responses preserve exact branch facts'
    Check ($lastResult -notmatch 'OtherProject|different') 'Untrusted CLI evidence stays out of the agent output'
    Check ((Get-FileHash -LiteralPath $indexPath).Hash -ceq $indexHash -and (Get-FileHash -LiteralPath (Join-Path $project $scenePath)).Hash -ceq $treeHash -and ((Git @('show-ref')) -join "`n") -ceq $refs) 'Git refs, index and authored scene are unchanged'

    if ($BenchmarkOutput) {
        $cases = @([ordered]@{ question='Which asset contains the staged OnSelect receiver?'; answer='Assets/StagedReceiver.asset';
            raw=@("git show :Game/$scenePath`n$changedScene","git show :Game/Assets/StagedReceiver.asset.meta`nguid: $guid");
            current=@("Asset inspection, Index`n$plainText","git show :Game/Assets/StagedReceiver.asset.meta`nguid: $guid");
            enriched=@("Asset inspection, Index, -ResolveReferences`n$indexText") })
        if ($UnityCliPath) {
            $cases += [ordered]@{ question='Which scene has a UnityEvent wiring change in this branch?'; answer=$scenePath;
                raw=@("Read merge-base Unity YAML, $scenePath`n$scene","Read tip Unity YAML, $scenePath`n$changedScene");
                current=@("Commit range summary`n$branchWithoutReview","Focused event diff`n$eventDiffText");
                enriched=@("Commit range summary, -BranchReview`n$reviewPreviewText") }
            $cases += [ordered]@{ question='Which saved scenes reference the prefab changed on disk?'; answer=@($scenePath,'Assets/OtherScene.unity');
                raw=@("Read saved $scenePath`n$changedScene","Read saved Assets/OtherScene.unity`n$(Get-Content -Raw "$project/Assets/OtherScene.unity")","Read saved Assets/Shared.prefab.meta`nguid: $prefabGuid");
                current=@("Worktree change summary`n$impactWithoutGraph","Read saved Assets/Shared.prefab.meta`nguid: $prefabGuid") + @($sceneReferenceReads | ForEach-Object { "Focused scene inspection`n$_" });
                enriched=@("Worktree change summary, -IncludeAffected`n$impactText") }
        }
        ConvertTo-Json -InputObject $cases -Depth 5 | Set-Content -LiteralPath $BenchmarkOutput -Encoding utf8
    }
    "Unity review integration assertions: $assertions"
} finally {
    $full = [IO.Path]::GetFullPath($root)
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    if (-not $full.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture cleanup escaped the temporary directory.' }
    if (Test-Path -LiteralPath $full) { Remove-Item -LiteralPath $full -Recurse -Force }
}
