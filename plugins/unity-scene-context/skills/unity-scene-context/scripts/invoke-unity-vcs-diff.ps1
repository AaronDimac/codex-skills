#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
 [Parameter(Mandatory=$true)][string]$AssetPath,
 [ValidateSet('Worktree','Index','Revision')][string]$Source='Worktree',
 [string]$FromRef='HEAD',[string]$ToRef,
 [ValidateRange(1,500)][int]$MaxGroups=50,
 [ValidateRange(1,500)][int]$MaxPropertiesPerGroup=20,
 [ValidateRange(1,10000)][int]$MaxValueCharacters=1000,
 [ValidateRange(2048,1048576)][int]$MaxOutputBytes=16384,
 [ValidateRange(0,1)][double]$NumericTolerance=0,
 [switch]$IncludeImpactSummary,[switch]$ResolveReferences,[string]$UnityCliPath,
 [string]$QueryJson,[string]$QueryJsonPath,
 [ValidateRange(1,67108864)][int]$MaxInputBytes=67108864,
 [ValidateRange(1,64)][int]$MaxDepth=64,
 [ValidateRange(1,1000000)][int]$MaxNodes=1000000
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking
try {
 $ctx=New-SerializedContext $UnityProjectRoot $AssetPath -RequireGit
 if([IO.Path]::GetExtension($ctx.Asset) -notin @('.unity','.prefab','.asset')){throw 'Select a .unity, .prefab, or text-serialized .asset'}
 if($Source -eq 'Revision' -and -not $ToRef){throw 'ToRef is required for Revision source'}
 $from=Resolve-ContextRevision $ctx $FromRef -AllowUnborn;$to=if($Source -eq 'Revision'){Resolve-ContextRevision $ctx $ToRef}else{$null}
 $query=Get-ContextQuery $QueryJson $QueryJsonPath
 $limits=Get-QueryLimits $query $MaxGroups $MaxPropertiesPerGroup $MaxValueCharacters $MaxOutputBytes
 $MaxGroups=$limits.MaxGroups;$MaxPropertiesPerGroup=$limits.MaxPropertiesPerGroup;$MaxValueCharacters=$limits.MaxValueCharacters;$MaxOutputBytes=$limits.MaxOutputBytes
 $oldCtx=$ctx
 $renamed=@(Get-ChangedAssetPaths $ctx $Source $FromRef $ToRef|Where-Object { (Get-AgentPathComparer).Equals($_.path,$ctx.Asset) -and $_.previousPath })
 if($renamed.Count){$oldCtx=New-SerializedContext $UnityProjectRoot $renamed[0].previousPath -RequireGit}
 $before=Read-AssetSnapshot (Get-AssetSnapshot $oldCtx 'Revision' $from $MaxInputBytes) $MaxInputBytes $MaxDepth $MaxNodes
 $after=Read-AssetSnapshot (Get-AssetSnapshot $ctx $Source $to $MaxInputBytes) $MaxInputBytes $MaxDepth $MaxNodes
 $before.Identity.ref=$FromRef;if($Source -eq 'Revision'){$after.Identity.ref=$ToRef}
 $cli=Get-SerializedCli $ctx $UnityCliPath
 $attribution=Get-CliSnapshotDiff $ctx $before $after $cli
 $result=Get-AssetComparison $ctx $before $after $query $MaxGroups $MaxPropertiesPerGroup $MaxValueCharacters $NumericTolerance $attribution.Matches
 $result.cliCompatibility=$cli.Classification;$result.cliOperationStates=$cli.OperationStates;$result.cliNotifications=$cli.Notifications;$result.cliVersion=$cli.Version;$result.warnings+=@($cli.Warnings)+@($attribution.Warnings)
 if($attribution.Used){$result.provider='unity-cli+serialized';foreach($group in $result.groups){$key=$group.object.classId+':'+$group.object.fileID;if($attribution.Labels.ContainsKey($key)){$label=$attribution.Labels[$key];$group.confidence=$label.confidence;if($label.hierarchyPath){$group.objectPath=$label.hierarchyPath}}}}
 if($renamed.Count){$result.previousAssetPath=$renamed[0].previousPath}
 $result.truncation.cliValueTruncations=$attribution.Truncations
 if ($ResolveReferences) {
     $properties = @($result.groups.properties)
     $oldTargets = Get-ReviewReferenceTargets $ctx $cli @($properties.before) $before.Identity 'baseline'
     $newTargets = Get-ReviewReferenceTargets $ctx $cli @($properties.after) $after.Identity 'candidate'
     $result.referenceTargets = @($oldTargets.items) + @($newTargets.items)
     $result.omissions.referenceTargets = $oldTargets.omitted + $newTargets.omitted
 }
 if($IncludeImpactSummary){$categories=@{};foreach($g in $result.groups){foreach($p in $g.properties){$category=if($g.component -in @('Transform','RectTransform')){'transforms'}elseif($p.property -match 'PersistentCalls'){'unityEvents'}elseif($p.before.state -eq 'reference' -or $p.after.state -eq 'reference'){'references'}elseif($g.component -match 'Collider'){'colliders'}elseif($p.property -eq 'm_IsActive'){'activeState'}else{'serializedProperties'};if(-not $categories.ContainsKey($category)){$categories[$category]=0};$categories[$category]++}};$result.impactSummary=[ordered]@{coverage=$result.coverage;categories=@($categories.GetEnumerator()|Sort-Object Key|ForEach-Object{[ordered]@{category=$_.Key;changeCount=$_.Value}})}}
 Write-SerializedResult $result $MaxOutputBytes
}catch{
 $result=[ordered]@{serializedAnalysisVersion='1.0';success=$false;provider='offline-exact';coverage='incomplete';totalChanges=$null;counts=$null;baseline=$null;candidate=$null;cliVersion=$null;groups=@();opaquePrefabOverrideGroups=0;truncation=@{};warnings=@();errors=@('Diff failed: '+$_.Exception.Message);omissions=[ordered]@{groups=0;properties=0;files=0}}
 Write-SerializedResult $result $MaxOutputBytes
}
