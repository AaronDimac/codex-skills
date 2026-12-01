#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
 [ValidateSet('Auto','Index','Worktree','Revision')][string]$Source='Auto',
 [string]$FromRef='HEAD',[string]$ToRef,[string[]]$AssetPaths,
 [switch]$BranchReview,[switch]$IncludeAffected,[string]$UnityCliPath,
 [ValidateRange(1,500)][int]$MaxFiles=50,
 [ValidateRange(2048,1048576)][int]$MaxOutputBytes=16384
)
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'unity-serialized-context.psm1') -DisableNameChecking
try {
 $ctx=New-SerializedContext $UnityProjectRoot -RequireGit
 if($Source -eq 'Revision' -and -not $ToRef){throw 'ToRef is required for Revision source'}
 if ($BranchReview -and ($Source -ne 'Revision' -or -not $PSBoundParameters.ContainsKey('FromRef'))) {
     throw '-BranchReview requires -Source Revision with explicit -FromRef and -ToRef.'
 }
 $explicitWorktree = $Source -eq 'Worktree'
 $from=Resolve-ContextRevision $ctx $FromRef -AllowUnborn;$to=if($Source -eq 'Revision'){Resolve-ContextRevision $ctx $ToRef}else{$null}
 $reviewSince = $null
 if ($BranchReview) {
     $reviewSince = $from
     $from = (Invoke-ContextGit $ctx @('merge-base',$reviewSince,$to)).Text.Trim()
     if ($from -notmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') { throw 'The branch range has no usable merge base.' }
     $FromRef = $from
     $ToRef = $to
 }
 if($Source -eq 'Auto'){$staged=@(Get-ChangedAssetPaths $ctx 'Index' $FromRef);$Source=if($staged.Count){'Index'}else{'Worktree'}}
 $files=@(Get-ChangedAssetPaths $ctx $Source $FromRef $ToRef)
 if($AssetPaths){$paths=[Collections.Generic.HashSet[string]]::new((Get-AgentPathComparer));foreach($path in $AssetPaths){[void]$paths.Add((New-SerializedContext $UnityProjectRoot $path).Asset)};$files=@($files|Where-Object { $paths.Contains($_.path) -or ($_.previousPath -and $paths.Contains($_.previousPath)) })}
 $r=New-SerializedResult $ctx 'change-summary';$r.Remove('groups');$r.source=$Source.ToLowerInvariant();$r.fromRevision=$from;$r.toRevision=$to;$r.totalFiles=$files.Count;$r.files=@();$r.omissions.files=[Math]::Max(0,$files.Count-$MaxFiles)
 if ($BranchReview -or $IncludeAffected) { $cli = New-ReviewCli $ctx $UnityCliPath }
 if ($BranchReview) {
     $review = Get-BranchReview $ctx $cli $files $reviewSince $from $to
     $r.branchReview = $review.result
     $r.branchReview.sinceRevision = $reviewSince
     $prioritized = @($files | Where-Object { $review.reasons.ContainsKey($_.path) })
     $files = $prioritized + @($files | Where-Object { -not $review.reasons.ContainsKey($_.path) })
     $r.branchReview.items = @(foreach ($file in @($prioritized | Select-Object -First $MaxFiles)) {
         [ordered]@{path=$file.path; reasons=$review.reasons[$file.path]}
     })
     $r.branchReview.omittedItems = $prioritized.Count - $r.branchReview.items.Count
 }
 if ($IncludeAffected) { $r.affected = Get-SceneAffected $ctx $cli $Source $from $to $reviewSince $explicitWorktree $MaxFiles }
 foreach($file in @($files|Select-Object -First $MaxFiles)){
   $fact=[ordered]@{path=$file.path;status=$file.status;previousPath=$file.previousPath}
   $fact.metaPair=if($file.path.EndsWith('.meta')){$file.path.Substring(0,$file.path.Length-5)}else{$file.path+'.meta'};$fact.pairChanged=(@($files|Where-Object {(Get-AgentPathComparer).Equals($_.path,$fact.metaPair)}).Count -gt 0)
   # Other project files are file-level evidence; only Assets supports semantic inspection.
   $selected=New-SerializedContext $UnityProjectRoot -RequireGit
   $selected.Asset=$file.path;$selected.FullPath=Join-Path $ctx.Project $file.path;$selected.RepoPath=$ctx.Prefix+$file.path
   $old=New-SerializedContext $UnityProjectRoot -RequireGit;$old.Asset=if($file.previousPath){$file.previousPath}else{$file.path};$old.RepoPath=$ctx.Prefix+$old.Asset
   $a=Get-AssetSnapshot $old 'Revision' $from;$b=Get-AssetSnapshot $selected $Source $to;$fact.baseline=$a.Identity;$fact.candidate=$b.Identity
   if($file.path.StartsWith('Assets/') -and [IO.Path]::GetExtension($file.path) -in @('.unity','.prefab','.asset')){
     $a=Read-AssetSnapshot $a;$b=Read-AssetSnapshot $b
     $diff=Get-AssetComparison $selected $a $b ([pscustomobject]@{}) ([int]::MaxValue) 1
     $fact.coverage=if($a.Document.Complete -and $b.Document.Complete){'complete'}else{'incomplete'};$fact.counts=$diff.counts;$fact.propertyChanges=$diff.totalChanges
     $fact.components=@($diff.groups|Group-Object component|ForEach-Object{[ordered]@{class=$_.Name;objectGroups=$_.Count;propertyChanges=($_.Group|ForEach-Object { $_.changeCount }|Measure-Object -Sum).Sum}})
     $fact.omittedComponentClasses=[Math]::Max(0,$fact.components.Count-20);$fact.components=@($fact.components|Select-Object -First 20)
     if($fact.omittedComponentClasses){if($fact.coverage -eq 'complete'){$fact.coverage='partial'};if($r.coverage -eq 'complete'){$r.coverage='partial'}}
     $fact.warnings=$diff.warnings;if($fact.coverage -eq 'incomplete'){$r.coverage='incomplete'}
   }else{$fact.coverage='file-level';if($file.path.EndsWith('.meta')){foreach($entry in @(@('before',$a),@('after',$b))){$guid=$null;if($entry[1].Bytes){$text=[Text.Encoding]::UTF8.GetString($entry[1].Bytes);$m=[regex]::Match($text,'(?m)^guid:\s*([0-9a-fA-F]{32})\s*$');if($m.Success){$guid=$m.Groups[1].Value}};$fact[$entry[0]+'Guid']=$guid};$fact.guidChanged=$fact.beforeGuid -cne $fact.afterGuid}}
   $r.files+=,$fact
 }
 if($r.omissions.files -and $r.coverage -eq 'complete'){$r.coverage='partial'}
 Write-SerializedResult $r $MaxOutputBytes
}catch{$r=[ordered]@{serializedAnalysisVersion='1.0';success=$false;coverage='incomplete';files=@();warnings=@();errors=@('Change summary failed: '+$_.Exception.Message);omissions=[ordered]@{groups=0;properties=0;files=0}};Write-SerializedResult $r $MaxOutputBytes}
