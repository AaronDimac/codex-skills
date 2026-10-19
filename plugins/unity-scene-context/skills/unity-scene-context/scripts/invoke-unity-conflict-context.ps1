#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$UnityProjectRoot,[string]$AssetPath,
 [ValidateRange(1,500)][int]$MaxGroups=50,
 [ValidateRange(1,500)][int]$MaxPropertiesPerGroup=20,
 [ValidateRange(1,10000)][int]$MaxValueCharacters=1000,
 [ValidateRange(2048,1048576)][int]$MaxOutputBytes=16384,
 [string]$UnityCliPath,[string]$QueryJson,[string]$QueryJsonPath
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking
try {
 $ctx=New-SerializedContext $UnityProjectRoot $AssetPath -RequireGit
 $r=New-SerializedResult $ctx 'conflict';$query=Get-ContextQuery $QueryJson $QueryJsonPath
 $limits=Get-QueryLimits $query $MaxGroups $MaxPropertiesPerGroup $MaxValueCharacters $MaxOutputBytes
 $MaxGroups=$limits.MaxGroups;$MaxPropertiesPerGroup=$limits.MaxPropertiesPerGroup;$MaxValueCharacters=$limits.MaxValueCharacters;$MaxOutputBytes=$limits.MaxOutputBytes
 $stages=(Invoke-ContextGit $ctx @('ls-files','--full-name','--unmerged','-z')).Text.Split([char]0)
 $inventory=[Collections.Hashtable]::new((Get-AgentPathComparer));foreach($stage in $stages){if($stage -match '^\d+ ([a-f0-9]+) ([123])\t(.+)$'){$path=$matches[3];if($path.StartsWith($ctx.Prefix,[StringComparison]::Ordinal)){$path=$path.Substring($ctx.Prefix.Length);if(-not $inventory.ContainsKey($path)){$inventory[$path]=@()};$inventory[$path]+=,[ordered]@{stage=[int]$matches[2];blobSha=$matches[1]}}}}
 $cli=Get-SerializedCli $ctx $UnityCliPath;$r.cliCompatibility=$cli.Classification;$r.cliOperationStates=$cli.OperationStates;$r.cliNotifications=$cli.Notifications;$r.cliVersion=$cli.Version;$r.warnings+=@($cli.Warnings)
 if(-not $AssetPath){$r.Remove('groups');$r.totalFiles=$inventory.Count;$r.files=@();foreach($path in @($inventory.Keys|Sort-Object)){if($r.files.Count -ge $MaxGroups){$r.omissions.files++;continue};$r.files+=,[ordered]@{path=$path;stages=$inventory[$path];semantic=([IO.Path]::GetExtension($path) -in @('.unity','.prefab','.asset'))}};Add-CliConflictContext $ctx $cli $r;Write-SerializedResult $r $MaxOutputBytes;return}
 if(-not $inventory.ContainsKey($ctx.Asset)){throw 'Selected asset has no unmerged Git stages'}
 if([IO.Path]::GetExtension($ctx.Asset) -notin @('.unity','.prefab','.asset')){throw 'Semantic conflict inspection requires .unity, .prefab, or .asset'}
 $base=Read-AssetSnapshot (Get-AssetSnapshot $ctx 'Stage1');$ours=Read-AssetSnapshot (Get-AssetSnapshot $ctx 'Stage2');$theirs=Read-AssetSnapshot (Get-AssetSnapshot $ctx 'Stage3')
 $r.base=$base.Identity;$r.ours=$ours.Identity;$r.theirs=$theirs.Identity;$r.totalChanges=0
 foreach($snapshot in @($base,$ours,$theirs)){$r.warnings+=@($snapshot.Document.Warnings);if(-not $snapshot.Document.Complete){$r.coverage='incomplete';$r.success=$false}}
 $maps=@();foreach($snapshot in @($base,$ours,$theirs)){$map=@{};foreach($o in $snapshot.Document.Objects){$map[$o.ClassID+':'+$o.FileID]=$o};$maps+=,$map}
 foreach($key in @(@($maps[0].Keys)+@($maps[1].Keys)+@($maps[2].Keys)|Sort-Object -Unique)){
   $a=$maps[0][$key];$b=$maps[1][$key];$c=$maps[2][$key];$o=if($b){$b}elseif($c){$c}else{$a};if(-not(Test-SelectedRecord $o $query)){continue};$properties=@()
   if(-not $a -or -not $b -or -not $c){$fields=@('<object>')}else{$af=Get-ProjectedFields $a $query;$bf=Get-ProjectedFields $b $query;$cf=Get-ProjectedFields $c $query;$fields=@(@($af.Keys)+@($bf.Keys)+@($cf.Keys)|Sort-Object -Unique)}
   foreach($field in $fields){if($field -ne '<object>' -and -not(Test-SelectedField $field $query)){continue}
     $av=if($field -eq '<object>'){if($a){$a.Root}else{$null}}else{$af[$field]};$bv=if($field -eq '<object>'){if($b){$b.Root}else{$null}}else{$bf[$field]};$cv=if($field -eq '<object>'){if($c){$c.Root}else{$null}}else{$cf[$field]}
     $as=[UnitySerialized.Reader]::Canonical($av);$bs=[UnitySerialized.Reader]::Canonical($bv);$cs=[UnitySerialized.Reader]::Canonical($cv)
     if($as -ceq $bs -and $as -ceq $cs){continue}
     $classification=if($bs -ceq $cs){'identical-edits'}elseif($as -ceq $bs){'theirs-only'}elseif($as -ceq $cs){'ours-only'}elseif($null -eq $bv -or $null -eq $cv){'delete-modify'}elseif($null -eq $av){'competing-additions'}else{'competing-values'}
     $fact=[ordered]@{property=$field;classification=$classification;base=Get-NodeValue $av $base.Document $MaxValueCharacters;ours=Get-NodeValue $bv $ours.Document $MaxValueCharacters;theirs=Get-NodeValue $cv $theirs.Document $MaxValueCharacters;choices=@('ours: retain our saved value or deletion','theirs: retain their saved value or deletion','manual: author a reviewed combined value')}
     $fact.kind=if($null -eq $av){'addition'}elseif($null -eq $bv -and $null -eq $cv){'deletion'}elseif($null -eq $bv -or $null -eq $cv){if($classification -eq 'delete-modify'){'delete-modify'}else{'deletion'}}else{'modification'}
     if($field -eq '<object>'){foreach($side in @('base','ours','theirs')){$node=if($side -eq 'base'){$av}elseif($side -eq 'ours'){$bv}else{$cv};$fact[$side]=if($node){[ordered]@{state='object'}}else{[ordered]@{state='missing'}}}}
     if(($bv -and $bv.Kind -eq 'sequence') -or ($cv -and $cv.Kind -eq 'sequence')){$fact.sequence='ordered; overlapping edits have no asserted safe element merge'}
     if($field -match '(m_Calls|m_Modifications)\[\d+\]'){$fact.sequence='ordered listener/override record; index shifts and overlapping edits require review'}
     if($field -match 'm_Father|m_Children|m_Component|m_GameObject'){$fact.category='hierarchy-or-components'}elseif($fact.ours.state -eq 'reference' -or $fact.theirs.state -eq 'reference'){$fact.category='reference'}elseif($field.StartsWith('m_Modification')){$fact.category='prefab-override'}
     $properties+=,$fact
   }
   $r.totalChanges+=$properties.Count;if(-not $properties.Count){continue};if($r.groups.Count -ge $MaxGroups){$r.omissions.groups++;$r.omissions.properties+=$properties.Count;continue}
   $identity=Get-RecordIdentity $o $(if($b){$ours.Document}elseif($c){$theirs.Document}else{$base.Document});$r.groups+=,[ordered]@{object=$identity;component=$o.Class;objectPath=$identity.objectPath;properties=@($properties|Select-Object -First $MaxPropertiesPerGroup)};$r.omissions.properties+=[Math]::Max(0,$properties.Count-$MaxPropertiesPerGroup)
 }
 Add-CliConflictContext $ctx $cli $r
 if($r.coverage -eq 'complete' -and ($r.omissions.groups -or $r.omissions.properties)){$r.coverage='partial'}
 if($r.coverage -eq 'incomplete'){$r.knownChanges=$r.totalChanges;$r.totalChanges=$null}
 Write-SerializedResult $r $MaxOutputBytes
}catch{$r=[ordered]@{serializedAnalysisVersion='1.0';success=$false;coverage='incomplete';groups=@();warnings=@();errors=@('Conflict context failed: '+$_.Exception.Message);omissions=[ordered]@{groups=0;properties=0;files=0}};Write-SerializedResult $r $MaxOutputBytes}
