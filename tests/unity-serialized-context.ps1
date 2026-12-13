#requires -Version 7.6
#requires -PSEdition Core
param([ValidateScript({Test-Path -LiteralPath $_ -PathType Leaf})][string]$UnityCliPath)
Import-Module (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'fixture-compiler.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
$root=Join-Path ([IO.Path]::GetTempPath()) ('unity-serialized-tests-'+[guid]::NewGuid().ToString('N'))
$helpers=Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts'
$cliPath=if($UnityCliPath){(Resolve-Path -LiteralPath $UnityCliPath).Path}else{Join-Path $root 'unity-cli-not-installed.exe'}
$assertions=0
function Check($condition,$message){$script:assertions++;if(-not $condition){throw $message}}
function WriteAsset($name,$text){[IO.File]::WriteAllText((Join-Path $root $name),$text,(New-Object Text.UTF8Encoding $false))}
function Helper($name,$extra=@{}) {
 $params=@{UnityProjectRoot=$root}
 $usesCli=$name -in @('invoke-unity-vcs-diff.ps1','invoke-unity-conflict-context.ps1')
 if($usesCli){$params.UnityCliPath=$cliPath}
 foreach($key in $extra.Keys){$params[$key]=$extra[$key]}
 $text=& (Join-Path $helpers $name) @params
 $parsed=$text|ConvertFrom-Json
 Check ([Text.Encoding]::UTF8.GetByteCount($text) -le $(if($extra.MaxOutputBytes){$extra.MaxOutputBytes}else{16384})) 'Output budget'
 Check ($text -notmatch '!u!|%YAML|<<<<<<<') 'Raw YAML leakage'
 if(-not $parsed.success){throw ($parsed.errors -join '; ')}
 if($usesCli -and -not $UnityCliPath){Check ($parsed.provider -eq 'offline-exact' -and $parsed.cliCompatibility -eq 'unavailable') 'Default suite never discovers the host CLI'}
 return $parsed
}
try {
 foreach($dir in @('Assets','Packages','ProjectSettings')){[void](New-Item -ItemType Directory -Path (Join-Path $root $dir) -Force)}
 git -C $root init -q;git -C $root config user.name Test;git -C $root config user.email test@invalid
 # Redirected stdin must preserve bytes even when the console uses BOM-bearing UTF-8.
 Import-Module (Join-Path $helpers 'unity-serialized-context.psm1') -DisableNameChecking
 $inputFixture=Join-Path $root 'stdin.bin'
 $originalEncoding=[Console]::InputEncoding
 try {
  foreach($encoding in @($originalEncoding,[Text.Encoding]::UTF8)){
   [Console]::InputEncoding=$encoding
   foreach($bytes in @([byte[]]@(),[Text.Encoding]::UTF8.GetBytes('Unicode '+[char]0x96EA),[byte[]]@(0,255,128,13,10),[byte[]]@(239,187,191,65))){
    [IO.File]::WriteAllBytes($inputFixture,$bytes)
    $expected=(git -C $root hash-object --no-filters -- $inputFixture).Trim()
    $actual=Invoke-LocalProcess -File (Get-Command git).Source -Arguments @('hash-object','--stdin') -Directory $root -InputBytes $bytes
    Check ($actual.ExitCode -eq 0 -and $actual.Text.Trim() -eq $expected) 'Exact stdin blob hash'
    Check ([Console]::InputEncoding.Equals($encoding)) 'Successful process restores console encoding'
   }
   $launchFailed=$false
   try {[void](Invoke-LocalProcess -File (Join-Path $root 'missing-process.exe') -Arguments @() -Directory $root -InputBytes ([byte[]]@(65)))}catch{$launchFailed=$true}
   Check $launchFailed 'Missing process launch must fail'
   Check ([Console]::InputEncoding.Equals($encoding)) 'Failed process restores console encoding'
  }
 }finally{[Console]::InputEncoding=$originalEncoding;Remove-Item -LiteralPath $inputFixture -ErrorAction SilentlyContinue}
 $asset=@"
%YAML 1.1
%TAG !u! tag:unity3d.com,2011:
--- !u!1 &1
GameObject:
  m_Name: 'Root 雪'
  m_Component:
  - component: {fileID: 2}
--- !u!4 &2
Transform:
  m_GameObject: {fileID: 1}
  m_Father: {fileID: 0}
  m_LocalPosition: {x: 0, y: 0, z: 0}
--- !u!114 &3
MonoBehaviour:
  m_GameObject: {fileID: 1}
  m_Script: {fileID: 11500000, guid: abcdefabcdefabcdefabcdefabcdefab, type: 3}
  count: 1
  blank: ''
  nil: null
  nested:
    value: 4
  array: [1, 2, 3]
  text: |-
    hello
    world
  clicked:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 1}
        m_MethodName: Start
        m_Mode: 1
--- !u!1001 &4
PrefabInstance:
  m_Modification:
    m_Modifications:
    - target: {fileID: 42, guid: abcdefabcdefabcdefabcdefabcdefab, type: 3}
      propertyPath: m_Name
      value: Renamed
      objectReference: {fileID: 0}
--- !u!4 &5 stripped
Transform:
  m_CorrespondingSourceObject: {fileID: 2, guid: abcdefabcdefabcdefabcdefabcdefab, type: 3}
"@
 WriteAsset 'Assets/Test.unity' $asset
 $referenceFixture=@'
--- !u!114 &1
MonoBehaviour:
  m_Script: {fileID: 11500000, guid: 0000000000000000e000000000000000, type: 3}
  target:
    fileID: 123
    guid: 00000000000000000000000000000123
  amount: 1e2
'@
 WriteAsset 'Assets/Guid.asset' $referenceFixture
 $refs=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Guid.asset';QueryJson='{"fieldPaths":["m_Script","target","amount"]}'}
 $fieldsByName=@{}
 foreach($field in $refs.groups[0].properties){$fieldsByName[$field.property]=$field.data}
 Check ($fieldsByName.m_Script.guid -ceq '0000000000000000e000000000000000' -and $fieldsByName.m_Script.resolution -eq 'external') 'Inline exponent-like GUID stays external'
 Check ($fieldsByName.target.guid -ceq '00000000000000000000000000000123') 'Block GUID retains leading zeroes'
 Check ($fieldsByName.amount.value -eq 100) 'Ordinary scientific notation still parses numerically'
 Remove-Item -LiteralPath (Join-Path $root 'Assets/Guid.asset')
 $unborn=Helper 'invoke-unity-change-summary.ps1';Check ($unborn.files.Count -eq 1) 'Unborn untracked discovery'
 git -C $root add .
 $unbornIndex=Helper 'invoke-unity-change-summary.ps1';Check ($unbornIndex.source -eq 'index' -and $unbornIndex.files[0].counts.added -eq 5) 'Unborn index candidate'
 WriteAsset 'ProjectSettings/ProjectVersion.txt' "m_EditorVersion: 6000.0.47f1`n"
 git -C $root add ProjectSettings/ProjectVersion.txt
 git -C $root commit -qm base
 $first=(git -C $root rev-parse HEAD).Trim()
 $overview=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity'};Check ($overview.totalObjects -eq 5) 'Object overview';Check ($overview.groups[0].properties.Count -eq 0) 'Discovery must be compact'
 # Execute the exact synthetic QueryJsonPath examples from the saved-analysis guide.
 $guide=[IO.File]::ReadAllText((Join-Path $helpers '../references/serialized-analysis-contract.md'))
 $queries=@([regex]::Matches($guide,"Set-Content -LiteralPath ./[^ ]+ -Value '([^']+)'"))
 Check ($queries.Count -eq 2) 'Guide exposes both synthetic query examples'
 $queryPath=Join-Path $root 'component-query.json'
 [IO.File]::WriteAllText($queryPath,$queries[0].Groups[1].Value)
 $events=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJsonPath=$queryPath}
 Check ($events.coverage -eq 'complete' -and $events.groups.Count -eq 1 -and $events.groups[0].object.fileID -eq '3') 'Documented known component selection'
 Check (@($events.groups[0].properties | Where-Object { $_.property -like '*.m_PersistentCalls.m_Calls*' }).Count -gt 0 -and @($events.groups[0].properties | Where-Object { $_.data.state -eq 'reference' }).Count -gt 0) 'Documented event/reference projections'
 [IO.File]::WriteAllText($queryPath,$queries[1].Groups[1].Value)
 $fields=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJsonPath=$queryPath;MaxPropertiesPerGroup=40;MaxOutputBytes=65536}
 Check ($fields.coverage -eq 'complete' -and $fields.groups[0].properties.Count -gt 0) 'Documented raised command limit executes'
 $detail=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJson='{"identities":["3"],"fieldPaths":["count","blank","nil","text"]}'}
 Check ($detail.groups[0].properties.Count -eq 4) 'Focused fields';Check (($detail.groups[0].properties|Where-Object property -eq nil).data.state -eq 'null') 'Null distinction'
 $gitFixtureDir=Join-Path $root 'ownership-fixture'
 $gitFixture=Join-Path $gitFixtureDir $(if($IsWindows){'git.exe'}else{'git'})
 # Exercise stderr propagation independently of the installed Git build and trust settings.
 New-FixtureExecutable -OutputPath $gitFixture -Source @'
System.Console.Error.WriteLine("fatal: detected dubious ownership in repository");
return 128;
'@
 $oldPath=$env:PATH
 try {
  $env:PATH=$gitFixtureDir+[IO.Path]::PathSeparator+$oldPath
  $failed=$false;try { $null=New-SerializedContext $root -RequireGit } catch { $failed=$_.Exception.Message -match 'dubious ownership' }
  Check $failed 'Git ownership failures retain the underlying explanation'
  $saved=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity'}
  Check ($saved.success -and $saved.coverage -eq 'complete') 'Standalone saved inspection survives inaccessible Git'
 } finally { $env:PATH=$oldPath }
 & (Get-Module unity-serialized-context) {
  param($project)
  function Invoke-ContextGit { throw [UnauthorizedAccessException]::new('Pipe denied') }
  $context=New-SerializedContext $project 'Assets/Test.unity'
  Check (-not $context.Repo -and (Get-AssetSnapshot $context).Identity.exists) 'Denied Git launch preserves worktree bytes'
  $denied=$false
  try { $null=New-SerializedContext $project -RequireGit } catch [UnauthorizedAccessException] { $denied=$true }
  Check $denied 'Denied Git launch must fail closed for Git sources'
 } $root
 WriteAsset 'Assets/Test.unity' ($asset.Replace('count: 1','count: 2').Replace('x: 0','x: 0.000001'))
 git -C $root add Assets/Test.unity
 $index=(git -C $root rev-parse ':Assets/Test.unity').Trim()
 WriteAsset 'Assets/Test.unity' ($asset.Replace('count: 1','count: 3'))
 $beforeIndex=(Get-FileHash (Join-Path $root '.git/index')).Hash
 $objectsBefore=@(Get-ChildItem (Join-Path $root '.git/objects') -File -Recurse).Count
 $diff=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Test.unity';Source='Index'}
 if($UnityCliPath){Check ($diff.provider -eq 'unity-cli+serialized' -and $diff.cliOperationStates.diff -eq 'validated') 'Explicit CLI integration must validate diff without falling back'}
 Check ($diff.candidate.blobSha -eq $index) 'Index provenance';Check ($diff.totalChanges -eq 2) 'Exact tiny transform changes and numeric property changes'
 $quiet=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Test.unity';Source='Index';NumericTolerance=0.00001}
 Check ($quiet.totalChanges -eq 1 -and $quiet.suppressedChanges -eq 1) 'Transform-only suppression'
 $summary=Helper 'invoke-unity-change-summary.ps1';Check ($summary.source -eq 'index') 'Auto staged priority'
 Check ((Get-FileHash (Join-Path $root '.git/index')).Hash -eq $beforeIndex) 'Index mutation';Check (@(Get-ChildItem (Join-Path $root '.git/objects') -File -Recurse).Count -eq $objectsBefore) 'Permanent object mutation'
 git -C $root commit -qm candidate
 $revision=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Test.unity';Source='Revision';FromRef=$first;ToRef='HEAD'};Check ($revision.totalChanges -eq 2) 'Revision diff'
 Remove-Item -LiteralPath (Join-Path $root 'Assets/Test.unity')
 $history=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';Source='Revision';Revision=$first};Check ($history.totalObjects -eq 5) 'Historical asset absent from worktree'
 $deletion=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Test.unity'};Check ($deletion.counts.removed -eq 5) 'Deleted objects retained'
 Import-Module (Join-Path $helpers 'unity-serialized-context.psm1') -DisableNameChecking
 foreach($bad in @("--- !u!1 &1`nGameObject:`n  a: 1`n  a: 2", "--- !u!1 &1`nGameObject:`n  a: *foo", "<<<<<<< ours`n")){$doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($bad),67108864,64,1000000);Check (-not $doc.Complete) 'Unsupported syntax must be incomplete'}
 $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($asset),67108864,64,3);Check (-not $doc.Complete) 'Node budget'

 # Compact event wiring and exact prefab override values.
 WriteAsset 'Assets/Test.unity' $asset
 $events=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJson='{"identities":["3"],"projections":["events"]}'}
 Check ($events.groups[0].properties[0].data.state -eq 'event') 'Compact listener state'
 $overrides=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJson='{"identities":["4"],"projections":["overrides"]}'}
 Check ($overrides.groups[0].properties[0].data.state -eq 'prefab-override') 'Compact exact override'
 # Binary input, duplicates, unsupported directives, malformed inline syntax.
 foreach($bad in @("--- !u!1 &1`nGameObject:`n  a: !thing x", "--- !u!1 &1`nGameObject:`n  a: {x: 1, x: 2}", "--- !u!1 &1`nGameObject:`n  a: [1, 2", "%YAML 1.2`n", "")){$doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($bad),67108864,64,1000000);Check (-not $doc.Complete) 'Malformed parser fixture'}
 $quoted="--- !u!114 &9`nMonoBehaviour:`n  quote: `"hi\n\u96EA`"`n  plain: one`n    two`n  nested: {a: [1, 'null', true], b: {fileID: 0}}`n"
 $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($quoted),67108864,64,1000000);Check $doc.Complete 'Quoted and nested inline parsing';Check ($doc.Objects[0].Fields['plain'].Value -eq 'one two') 'Multiline plain scalar'
 $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($quoted),67108864,1,1000000);Check (-not $doc.Complete) 'Depth budget'
 # Large fixture output follows selected query, not the input size.
 $builder=New-Object Text.StringBuilder
 for($i=10;$i -lt 2010;$i++){[void]$builder.Append("--- !u!114 &$i`nMonoBehaviour:`n  m_Name: Object$i`n  note: "+('x'*1000)+"`n  value: $i`n")}
 WriteAsset 'Assets/Large.asset' $builder.ToString()
 $large=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Large.asset';MaxOutputBytes=2048}
 Check ($large.coverage -eq 'partial' -and $large.omissions.groups -eq 2000-$large.groups.Count) 'Exact budget omission count'
 $focus=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Large.asset';MaxOutputBytes=2048;QueryJson='{"identities":["2009"],"fieldPaths":["value"]}'}
 Check ($focus.groups[0].properties[0].data.value -eq 2009) 'Focused follow-up recovers omitted object'
 Write-Output "Budget report: inputBytes=$((Get-Item (Join-Path $root 'Assets/Large.asset')).Length); outputBytes=$([Text.Encoding]::UTF8.GetByteCount(($focus|ConvertTo-Json -Depth 30 -Compress)))"
 $longValue=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Large.asset';MaxValueCharacters=20;QueryJson='{"identities":["2009"],"fieldPaths":["note"]}'}
 Check ($longValue.coverage -eq 'partial' -and $longValue.omissions.values -eq 1 -and $longValue.groups[0].properties[0].data.originalCharacters -eq 1000) 'Explicit bounded long-value coverage'
 # .meta GUID evidence and non-asset project files remain file-level.
 WriteAsset 'Assets/Test.unity.meta' "guid: abcdefabcdefabcdefabcdefabcdefab`n"
 WriteAsset 'ProjectSettings/Setting.txt' 'changed'
 $files=Helper 'invoke-unity-change-summary.ps1' @{Source='Worktree'}
 Check (@($files.files|Where-Object path -eq 'ProjectSettings/Setting.txt').Count -eq 1) 'Other project files'
 Check (($files.files|Where-Object path -eq 'Assets/Test.unity.meta').afterGuid -eq 'abcdefabcdefabcdefabcdefabcdefab') 'Meta GUID'
 $boundedSummary=Helper 'invoke-unity-change-summary.ps1' @{Source='Worktree';MaxOutputBytes=2048}
 Check ($boundedSummary.omissions.files -gt 0 -and $boundedSummary.coverage -eq 'partial') 'Summary output budget'
 # Renamed saved files use the old exact baseline path.
 git -C $root reset --hard -q HEAD
 git -C $root mv Assets/Test.unity Assets/Renamed.unity
 $rename=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Renamed.unity';Source='Index'}
 Check ($rename.previousAssetPath -eq 'Assets/Test.unity' -and $rename.totalChanges -eq 0) 'Rename baseline'
 git -C $root reset --hard -q HEAD
 # Three exact stage blobs, with competing, one-sided, identical, and ordered changes.
 $baseText=$asset;$oursText=$asset.Replace('count: 1','count: 4').Replace('value: 4','value: 5').Replace('array: [1, 2, 3]','array: [2, 1, 3]')
 $theirsText=$asset.Replace('count: 1','count: 6').Replace('value: 4','value: 5').Replace("blank: ''","blank: 'set'").Replace('array: [1, 2, 3]','array: [1, 3, 2]')
 $blobs=@();foreach($text in @($baseText,$oursText,$theirsText)){WriteAsset 'Assets/Stage.asset' $text;$blobs+=,(git -C $root hash-object -w -- Assets/Stage.asset).Trim()}
 git -C $root update-index --force-remove Assets/Test.unity
 $stageLines="100644 $($blobs[0]) 1`tAssets/Test.unity`n100644 $($blobs[1]) 2`tAssets/Test.unity`n100644 $($blobs[2]) 3`tAssets/Test.unity"
 [void](Invoke-ContextGit (New-SerializedContext $root) @('update-index','--index-info') @{} ([Text.Encoding]::UTF8.GetBytes($stageLines+"`n")))
 $indexBefore=(Get-FileHash (Join-Path $root '.git/index')).Hash
 $conflict=Helper 'invoke-unity-conflict-context.ps1' @{AssetPath='Assets/Test.unity'}
 $facts=@($conflict.groups|ForEach-Object{$_.properties})
 Check (($facts|Where-Object property -eq count).classification -eq 'competing-values') 'Competing stage values'
 Check (($facts|Where-Object property -eq nested.value).classification -eq 'identical-edits') 'Identical stage edits'
 Check (($facts|Where-Object property -eq blank).classification -eq 'theirs-only') 'One-sided stage edit'
 Check (($facts|Where-Object property -eq array).sequence -match 'no asserted safe') 'Conservative ordered conflict'
 $boundedConflict=Helper 'invoke-unity-conflict-context.ps1' @{AssetPath='Assets/Test.unity';MaxOutputBytes=2048}
 Check ($boundedConflict.coverage -eq 'partial' -and $boundedConflict.omissions.properties -gt 0) 'Conflict output budget'
 $inventory=Helper 'invoke-unity-conflict-context.ps1'
 if($UnityCliPath){Check ($inventory.cliOperationStates.conflicts -eq 'validated' -and $conflict.cliOperationStates.explain -eq 'validated') 'Explicit CLI integration must validate conflict/explain contracts'}
 Check ($inventory.totalFiles -eq 1) 'Conflict inventory'
 Check ((Get-FileHash (Join-Path $root '.git/index')).Hash -eq $indexBefore) 'Conflict reads preserve index'
 git -C $root update-index --force-remove Assets/Test.unity
 $stageLines="100644 $($blobs[0]) 1`tAssets/Test.unity`n100644 $($blobs[1]) 2`tAssets/Test.unity`n"
 [void](Invoke-ContextGit (New-SerializedContext $root) @('update-index','--index-info') @{} ([Text.Encoding]::UTF8.GetBytes($stageLines)))
 $missing=Helper 'invoke-unity-conflict-context.ps1' @{AssetPath='Assets/Test.unity'};Check (-not $missing.theirs.exists) 'Missing stage'
 Check (@($missing.groups|ForEach-Object{$_.properties}|Where-Object classification -eq delete-modify).Count -gt 0) 'Delete/modify classification'

 # Array elements and missing fields can be recovered without dumping their parent.
 WriteAsset 'Assets/Test.unity' $asset
 $element=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Test.unity';QueryJson='{"identities":["3"],"fieldPaths":["array[1]","absent"]}'}
 Check (($element.groups[0].properties|Where-Object property -eq 'array[1]').data.value -eq 2) 'Focused array element'
 Check (($element.groups[0].properties|Where-Object property -eq absent).data.state -eq 'missing') 'Explicit missing property'
 # Input parsing failure has bounded JSON and cannot report no changes.
 WriteAsset 'Assets/Bad.asset' "--- !u!114 &1`nMonoBehaviour:`n  a: *alias`n"
 $badText=& (Join-Path $helpers 'invoke-unity-vcs-diff.ps1') -UnityProjectRoot $root -AssetPath Assets/Bad.asset -MaxOutputBytes 2048 -UnityCliPath $cliPath
 $bad=$badText|ConvertFrom-Json
 Check (-not $bad.success -and $bad.coverage -eq 'incomplete' -and $null -eq $bad.totalChanges) 'Incomplete is not no changes'
 Check ([Text.Encoding]::UTF8.GetByteCount($badText) -le 2048 -and $badText -notmatch '\*alias') 'Bounded failure without YAML lines'
 # Nested project discovery excludes sibling/repository changes.
 git -C $root reset --hard -q HEAD
 $nested=Join-Path $root 'Nested'
 foreach($directory in @('Assets','Packages','ProjectSettings')){[void](New-Item -ItemType Directory -Path (Join-Path $nested $directory) -Force)}
 [IO.File]::WriteAllText((Join-Path $nested 'Assets/Nested.prefab'),$asset)
 [IO.File]::WriteAllText((Join-Path $nested 'Packages/manifest.json'),'{}')
 [IO.File]::WriteAllText((Join-Path $nested 'ProjectSettings/ProjectVersion.txt'),'fixture')
 git -C $root add Nested;git -C $root commit -qm nested
 WriteAsset 'Assets/Outer.asset' $asset;git -C $root add Assets/Outer.asset
 [IO.File]::WriteAllText((Join-Path $nested 'Assets/Nested.prefab'),$asset.Replace('count: 1','count: 9'))
 $nestedSummary=(& (Join-Path $helpers 'invoke-unity-change-summary.ps1') -UnityProjectRoot $nested)|ConvertFrom-Json
 Check ($nestedSummary.success -and $nestedSummary.source -eq 'worktree' -and $nestedSummary.totalFiles -eq 1) 'Auto is project scoped'
 $nestedIndex=(& (Join-Path $helpers 'invoke-unity-asset-context.ps1') -UnityProjectRoot $nested -AssetPath Assets/Nested.prefab -Source Index)|ConvertFrom-Json
 Check ($nestedIndex.success -and $nestedIndex.source.blobSha -eq (git -C $root rev-parse ':Nested/Assets/Nested.prefab').Trim()) 'Nested index paths'
 # Real CLI identity churn must recover only a unique nomination when available.
 WriteAsset 'Assets/Identity.prefab' "--- !u!1 &1`nGameObject:`n  m_Name: Identity`n  m_IsActive: 1`n"
 git -C $root add Assets/Identity.prefab;git -C $root commit -qm identity
 WriteAsset 'Assets/Identity.prefab' "--- !u!1 &2`nGameObject:`n  m_Name: Identity`n  m_IsActive: 0`n"
 $identityDiff=Helper 'invoke-unity-vcs-diff.ps1' @{AssetPath='Assets/Identity.prefab'}
 if($UnityCliPath){Check ($identityDiff.provider -eq 'unity-cli+serialized' -and $identityDiff.totalChanges -eq 1 -and $identityDiff.groups[0].confidence -eq 'likely') 'Explicit CLI integration must recover the unique likely identity match'}else{Check ($identityDiff.counts.added -eq 1 -and $identityDiff.counts.removed -eq 1) 'Offline churn remains additions/removals'}
 # Quoted multiline and folded block strings are parsed locally.
 $multiline="--- !u!114 &1`nMonoBehaviour:`n  quoted: 'hello`n    world'`n  folded: >-`n    hello`n    world`n  flow: [1,`n    2]`n"
 $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($multiline),67108864,64,1000000)
 Check ($doc.Complete -and $doc.Objects[0].Fields['quoted'].Value -eq 'hello world' -and $doc.Objects[0].Fields['folded'].Value -eq 'hello world') 'Multiline string fixtures'
 # Anonymized observed layout: the closing quote is at column zero, before later records.
 $observed=@'
--- !u!114 &10
MonoBehaviour:
  message: "Line\_one\n
    Line two with \"quoted\" text

"
  enabled: 1
--- !u!1 &11
GameObject:
  m_Name: Later object
--- !u!114 &12
MonoBehaviour:
  m_GameObject: {fileID: 11}
  count: 7
'@
 $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($observed),67108864,64,1000000)
 Check ($doc.Complete -and $doc.Objects.Count -eq 3 -and $doc.ByID['12'].Fields['count'].Value -eq 7) 'Column-zero delimiter preserves subsequent records'
 Check ($doc.ByID['10'].Fields['message'].Value.Contains('"quoted"') -and $doc.ByID['10'].Fields['message'].Value.Contains("`n")) 'Escaped quotes and blank lines keep existing decoding'
 Check ($doc.ByID['10'].Fields['message'].Value.Contains("Line$([char]0x00a0)one")) 'Observed YAML nonbreaking-space escape decodes exactly'
 foreach ($text in @(
  "--- !u!114 &1`nMonoBehaviour:`n  text: 'first`n    second`n'`n  next: 1`n",
  "--- !u!114 &1`nMonoBehaviour:`n  text: `"first`n    second`"`n  next: 1`n"
 )) {
  $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes($text),67108864,64,1000000)
  Check ($doc.Complete -and $doc.Objects[0].Fields['next'].Value -eq 1) 'Single and double quoted multiline delimiters'
 }
 foreach ($tail in @('', "`n--- !u!1 &2`nGameObject:`n  m_Name: Later", "`n  next: 1", "`n`" trailing", "`n]")) {
  $doc=[UnitySerialized.Reader]::Parse([Text.Encoding]::UTF8.GetBytes("--- !u!114 &1`nMonoBehaviour:`n  text: `"unfinished"+$tail),67108864,64,1000000)
  Check (-not $doc.Complete -and -not $doc.ByID.ContainsKey('2')) 'Malformed multiline input is never skipped or certified complete'
 }
 # Linked worktree uses the common object database, not a .git directory assumption.
 $linked=Join-Path $root 'linked-fixture'
 git -C $root worktree add --detach -q $linked HEAD
 try {
  $linkedProject=Join-Path $linked 'Nested'
  $linkedData=(& (Join-Path $helpers 'invoke-unity-vcs-diff.ps1') -UnityProjectRoot $linkedProject -AssetPath Assets/Nested.prefab -UnityCliPath $cliPath)|ConvertFrom-Json
  Check ($linkedData.success -and $linkedData.totalChanges -eq 0) 'Linked worktree exact snapshots'
 }finally{git -C $root worktree remove --force $linked}
 $hierarchy=@'
--- !u!1 &1
GameObject:
  m_Name: Stage
  m_IsActive: 0
--- !u!4 &2
Transform:
  m_GameObject: {fileID: 1}
  m_Father: {fileID: 0}
--- !u!1 &9
GameObject:
  m_Name: 'Lamp'
--- !u!224 &-8
RectTransform:
  m_GameObject: {fileID: 9}
  m_Father: {fileID: 2}
  m_LocalPosition: {x: 0, y: 2, z: -0.1250}
--- !u!1 &7
GameObject:
  m_Name: Lamp
--- !u!1 &5 stripped
GameObject:
  m_Name: Lamp
--- !u!1 &12
GameObject:
  m_Name: '2026-12-13T09:30:00Z'
'@
 WriteAsset 'Assets/Names.prefab' $hierarchy
 $timestamp=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/Names.prefab';QueryJson='{"objectNames":["2026-12-13T09:30:00Z"]}'}
 Check ($timestamp.totalMatches -eq 1 -and $timestamp.matches[0].fileID -ceq '12') 'ISO timestamp names remain exact strings'
 $names=@{AssetPath='Assets/Names.prefab';QueryJson='{"objectNames":["Lamp","Stage","Lamp","Missing"]}'}
 $found=Helper 'invoke-unity-asset-context.ps1' $names
 Check ($found.coverage -eq 'complete' -and ($found.matches.fileID -join ',') -ceq '1,9,7') 'Exact names preserve duplicates and skip stripped records'
 Check ($found.matches[0].active -ceq '0' -and $found.matches[0].parentTransformFileID -ceq '0') 'Inactive root'
 Check ($found.matches[1].parent.name -ceq 'Stage' -and $found.matches[1].transformFileID -ceq '-8' -and $found.matches[1].localPosition.z -ceq '-0.1250') 'Parent and exact RectTransform position'
 Check ($null -eq $found.matches[2].parentTransformFileID) 'Missing Transform is not a root'
 $few=Helper 'invoke-unity-asset-context.ps1' ($names+@{MaxGroups=1})
 Check ($few.coverage -eq 'partial' -and $few.omissions.matches -eq 2 -and $few.totalMatches -eq 3) 'Count before applying match limits'
 $none=Helper 'invoke-unity-asset-context.ps1' @{AssetPath=$names.AssetPath;QueryJson='{"objectNames":["lamp"]}'}
 Check ($none.totalMatches -eq 0 -and $none.coverage -eq 'complete') 'Case sensitive name selection'
 foreach($invalid in @('{"objectNames":[]}','{"objectNames":"Lamp"}','{"objectNames":[null]}','{"objectNames":["Lamp"],"callback":{}}')){
  $failure=& (Join-Path $helpers 'invoke-unity-asset-context.ps1') -UnityProjectRoot $root -AssetPath $names.AssetPath -QueryJson $invalid | ConvertFrom-Json
  Check (-not $failure.success) 'Reject malformed name selectors'
 }
 # Execute the published callback trace against distracting outgoing calls and shifted listeners.
 $narrationCall=@'
      - m_Target: {fileID: 303}
        m_MethodName: Narrate
        m_Mode: 1
        m_CallState: 2
'@
 $relocateCall=@'
      - m_Target: {fileID: __TARGET__}
        m_MethodName: Relocate
        m_Mode: 1
        m_CallState: 2
'@
 $callbackAsset=@'
--- !u!1 &101
GameObject:
  m_Name: Runtime fixture
  m_Component:
  - component: {fileID: 102}
  - component: {fileID: 103}
  - component: {fileID: 104}
__ATTACHED_TARGET__
--- !u!4 &102
Transform:
  m_GameObject: {fileID: 101}
  m_Father: {fileID: 0}
  m_LocalPosition: {x: 0, y: 0, z: 0}
--- !u!114 &103
MonoBehaviour:
  m_GameObject: {fileID: 101}
  onTaskStarted:
    m_PersistentCalls:
      m_Calls:
__CALLS__
--- !u!114 &104
MonoBehaviour:
  m_GameObject: {fileID: 101}
  onFinished:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 303}
        m_MethodName: Emit
        m_Mode: 1
        m_CallState: 2
__SEPARATE_OWNER__
--- !u!114 &__TARGET__
MonoBehaviour:
  m_GameObject: {fileID: __OWNER__}
  onArrived:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 303}
        m_MethodName: Emit
        m_Mode: 1
        m_CallState: 2
--- !u!1 &301
GameObject:
  m_Name: Distracting signal owner
  m_Component:
  - component: {fileID: 302}
  - component: {fileID: 303}
--- !u!4 &302
Transform:
  m_GameObject: {fileID: 301}
  m_Father: {fileID: 0}
  m_LocalPosition: {x: 0, y: 0, z: 0}
--- !u!114 &303
MonoBehaviour:
  m_GameObject: {fileID: 301}
'@
 $separateOwner=@'
--- !u!1 &201
GameObject:
  m_Name: Separate arrival marker
  m_Component:
  - component: {fileID: 202}
  - component: {fileID: 213}
--- !u!4 &202
Transform:
  m_GameObject: {fileID: 201}
  m_Father: {fileID: 0}
  m_LocalPosition: {x: -3.500, y: -0, z: 0.06200}
'@
 $calls=$narrationCall+"`n"+$relocateCall
 $left=$callbackAsset.Replace('__CALLS__',$calls).Replace('__TARGET__','113').Replace('__OWNER__','101').Replace('__ATTACHED_TARGET__','  - component: {fileID: 113}').Replace('__SEPARATE_OWNER__','')
 $right=$callbackAsset.Replace('__CALLS__',$relocateCall+"`n"+$narrationCall).Replace('__TARGET__','213').Replace('__OWNER__','201').Replace('__ATTACHED_TARGET__','').Replace('__SEPARATE_OWNER__',$separateOwner)
 WriteAsset 'Assets/CallbackLeft.unity' $left
 WriteAsset 'Assets/CallbackRight.unity' $right
 $example=[regex]::Match($guide,'(?s)<!-- callback-trace-example -->\s*```powershell\s*\r?\n(.*?)\r?\n```\s*<!-- /callback-trace-example -->')
 Check $example.Success 'Callback trace example is executable from the canonical guide'
 $traceCode=$example.Groups[1].Value.Replace('<skill>/scripts/invoke-unity-asset-context.ps1',(Join-Path $helpers 'invoke-unity-asset-context.ps1').Replace("'","''")).Replace('<project>',$root.Replace("'","''"))
 Push-Location $root
 try {
  $trace=& ([scriptblock]::Create($traceCode))
  Check ($trace.listener.sourceComponentID -ceq '103' -and $trace.listener.listenerPath -ceq 'onTaskStarted.m_PersistentCalls.m_Calls[1]') 'Requested incoming callback selected after narration, with exact source'
  Check ($trace.listener.data.m_Target.fileID -ceq '113' -and $trace.listener.data.m_MethodName.value -ceq 'Relocate' -and $trace.listener.data.m_Mode.value -eq 1 -and $trace.listener.data.m_CallState.value -eq 2) 'Complete callback tuple retained'
  Check ($trace.owner.object.fileID -ceq '101' -and $trace.placement.object.fileID -ceq '102' -and $trace.source.kind -ceq 'worktree') 'Callback follows returned target owner and Transform with provenance'
  $otherTrace=& ([scriptblock]::Create($traceCode.Replace('Assets/CallbackLeft.unity','Assets/CallbackRight.unity')))
  Check ($otherTrace.listener.listenerPath -ceq 'onTaskStarted.m_PersistentCalls.m_Calls[0]' -and $otherTrace.listener.data.m_Target.fileID -ceq '213' -and $otherTrace.owner.object.fileID -ceq '201') 'Second asset resolved independently after listener reorder and target change'
  $coordinates=@{};foreach($property in $otherTrace.placement.properties){$coordinates[$property.property]=if($property.data.PSObject.Properties['spelling']){[string]$property.data.spelling}else{[string]$property.data.value}}
  Check ($coordinates['m_LocalPosition.x'] -ceq '-3.500' -and $coordinates['m_LocalPosition.y'] -ceq '-0' -and $coordinates['m_LocalPosition.z'] -ceq '0.06200') ('Exact numeric spellings survive callback placement trace: '+($coordinates|ConvertTo-Json -Compress))
  $absent=Helper 'invoke-unity-asset-context.ps1' @{AssetPath='Assets/CallbackLeft.unity';QueryJson='{"identities":["201"]}'}
  Check ($absent.coverage -ceq 'complete' -and $absent.selectedObjects -eq 0 -and $absent.groups.Count -eq 0) 'Separate destination absent from fully parsed left fixture'
  $sameMethod=$left.Replace('m_MethodName: Emit','m_MethodName: Relocate')
  WriteAsset 'Assets/CallbackLeft.unity' $sameMethod
  $narrowTrace=& ([scriptblock]::Create($traceCode.Replace("@('103', '104')","@('103')")))
  Check ($narrowTrace.listener.sourceComponentID -ceq '103' -and $narrowTrace.listener.data.m_Target.fileID -ceq '113') 'Component fileID scopes the same method away from unrelated listeners'
  foreach($case in @(
   @{Name='same method on another component';Asset=$sameMethod;Code=$traceCode;Error='found 2'},
   @{Name='duplicate methods';Asset=$left.Replace('m_MethodName: Narrate','m_MethodName: Relocate');Code=$traceCode;Error='found 2'},
   @{Name='no method';Asset=$left.Replace('m_MethodName: Relocate','m_MethodName: Different');Code=$traceCode;Error='found 0'},
   @{Name='method case';Asset=$left.Replace('m_MethodName: Relocate','m_MethodName: relocate');Code=$traceCode;Error='found 0'},
   @{Name='partial output';Asset=$left;Code=$traceCode.Replace('-QueryJsonPath $queryPath','-MaxPropertiesPerGroup 1 -QueryJsonPath $queryPath');Error='complete successful inspection'},
   @{Name='incomplete parse';Asset=$left;Code=$traceCode.Replace('-QueryJsonPath $queryPath','-MaxNodes 1 -QueryJsonPath $queryPath');Error='complete successful inspection'},
   @{Name='missing coordinate';Asset=$left.Replace('x: 0, y: 0, z: 0','x: 0, y: 0');Code=$traceCode;Error='Unresolved or truncated'},
   @{Name='unresolved target';Asset=$left.Replace('m_Target: {fileID: 113}','m_Target: {fileID: 999}');Code=$traceCode;Error='Target owner is unresolved'}
  )) {
   WriteAsset 'Assets/CallbackLeft.unity' $case.Asset
   $rejected=$false;try{$null=& ([scriptblock]::Create($case.Code))}catch{$rejected=$_.Exception.Message -like ('*'+$case.Error+'*')}
   Check $rejected ('Callback example refuses '+$case.Name)
  }
 }finally{Pop-Location}
 Write-Output "Serialized workflow assertions: $assertions; real CLI: $($diff.cliVersion); provider: $($diff.provider)"
} finally {if(Test-Path -LiteralPath $root){$full=[IO.Path]::GetFullPath($root);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar;if($full.StartsWith($temp,(Get-AgentPathComparison))){Remove-Item -LiteralPath $full -Force -Recurse}}}
