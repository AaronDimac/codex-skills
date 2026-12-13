#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
 [Parameter(Mandatory=$true)][string]$AssetPath,
 [ValidateSet('Worktree','Index','Revision')][string]$Source='Worktree',
 [string]$Revision,[string]$QueryJson,[string]$QueryJsonPath,[switch]$ResolveReferences,[string]$UnityCliPath,
 [ValidateRange(1,500)][int]$MaxGroups=50,
 [ValidateRange(1,500)][int]$MaxPropertiesPerGroup=20,
 [ValidateRange(1,10000)][int]$MaxValueCharacters=1000,
 [ValidateRange(2048,1048576)][int]$MaxOutputBytes=16384,
 [ValidateRange(1,67108864)][int]$MaxInputBytes=67108864,
 [ValidateRange(1,64)][int]$MaxDepth=64,
 [ValidateRange(1,1000000)][int]$MaxNodes=1000000
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking
try {
 $ctx=New-SerializedContext $UnityProjectRoot $AssetPath -RequireGit:($Source -ne 'Worktree')
 if([IO.Path]::GetExtension($ctx.Asset) -notin @('.unity','.prefab','.asset')){throw 'Select a .unity, .prefab, or text-serialized .asset'}
 if($Source -eq 'Revision' -and -not $Revision){throw 'Revision is required for Revision source'}
 $query=Get-ContextQuery $QueryJson $QueryJsonPath -AllowFocused
 $focused=$query.callback -or $query.prefabSources -or $query.objectNames
 if ($focused) {
     if (-not $PSBoundParameters.ContainsKey('MaxGroups')) { $MaxGroups=20 }
     if (-not $PSBoundParameters.ContainsKey('MaxOutputBytes')) { $MaxOutputBytes=4096 }
 }
 $limits=Get-QueryLimits $query $MaxGroups $MaxPropertiesPerGroup $MaxValueCharacters $MaxOutputBytes
 $MaxGroups=$limits.MaxGroups;$MaxPropertiesPerGroup=$limits.MaxPropertiesPerGroup;$MaxValueCharacters=$limits.MaxValueCharacters;$MaxOutputBytes=$limits.MaxOutputBytes
 $snapshot=Read-AssetSnapshot (Get-AssetSnapshot $ctx $Source $Revision $MaxInputBytes) $MaxInputBytes $MaxDepth $MaxNodes
 $result=if ($focused) { Get-FocusedAssetInspection $ctx $snapshot $query $MaxGroups }
     else { Get-AssetInspection $ctx $snapshot $query $MaxGroups $MaxPropertiesPerGroup $MaxValueCharacters }
 if(-not $snapshot.Identity.exists){$result.success=$false;$result.coverage='incomplete';$result.errors=@('Asset absent from selected source')}
 if ($ResolveReferences) {
     $values=if ($focused) {
         $null=Write-SerializedResult $result $MaxOutputBytes
         $result.matches
     } else { $result.groups.properties.data }
     $cli = if ($ctx.Repo -and $Source -ne 'Index' -and (-not $focused -or @(Find-SelectedReferenceGuids @($values)).Count)) { New-ReviewCli $ctx $UnityCliPath }
     $targets = Get-ReviewReferenceTargets $ctx $cli @($values) $snapshot.Identity 'source'
     $result.referenceTargets = $targets.items
     $result.omissions.referenceTargets = $targets.omitted
 }
 Write-SerializedResult $result $MaxOutputBytes
}catch{
 $result=[ordered]@{serializedAnalysisVersion='1.0';success=$false;provider='offline-exact';coverage='incomplete';warnings=@();errors=@('Asset context failed: '+$_.Exception.Message);omissions=[ordered]@{groups=0;properties=0;files=0};groups=@()}
 Write-SerializedResult $result $MaxOutputBytes
}
