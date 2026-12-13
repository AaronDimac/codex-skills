#requires -Version 7.6
#requires -PSEdition Core
Import-Module (Join-Path $PSScriptRoot 'agent-platform.psm1') -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'unity-cli-support.psm1') -Force -DisableNameChecking
$ErrorActionPreference='Stop'
if(-not ('UnitySerialized.Reader' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot '../assets/serialized/UnitySerializedReader.cs') }

function Invoke-LocalProcess {
    param([string]$File,[string[]]$Arguments,[string]$Directory,[hashtable]$Environment=@{},[byte[]]$InputBytes,[int]$MaxBytes=67108864)
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$File;$start.WorkingDirectory=$Directory;$start.UseShellExecute=$false;$start.CreateNoWindow=$true
    $start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    # Some launchers provide both Path and PATH; .NET Framework's lazy getter throws.
    try {$processEnvironment=$start.get_EnvironmentVariables()}catch{$processEnvironment=$start.get_EnvironmentVariables();$processEnvironment.Clear();foreach($entry in [Environment]::GetEnvironmentVariables().GetEnumerator()){$processEnvironment[$entry.Key]=[string]$entry.Value}}
    foreach($key in $Environment.Keys){$processEnvironment[$key]=[string]$Environment[$key]}
    $processEnvironment['GIT_OPTIONAL_LOCKS']='0'
    $processEnvironment['UNITY_NO_CLI_INVOKED_TELEMETRY']='1'
    if($null -ne $InputBytes){
        $start.RedirectStandardInput=$true
        $inputEncoding=New-Object Text.UTF8Encoding $false
        if($start.PSObject.Properties['StandardInputEncoding']){$start.StandardInputEncoding=$inputEncoding}
    }
    $process=New-Object Diagnostics.Process;$process.StartInfo=$start
    try {
        # .NET Framework inherits Console.InputEncoding and its StreamWriter can
        # emit a BOM even when callers write only to BaseStream. Limit the fallback
        # to startup and restore the caller's encoding even if process launch fails.
        if($null -ne $InputBytes -and -not $start.PSObject.Properties['StandardInputEncoding']){
            $previousInputEncoding=[Console]::InputEncoding
            try {[Console]::InputEncoding=$inputEncoding;[void]$process.Start()}
            finally {[Console]::InputEncoding=$previousInputEncoding}
        }else{[void]$process.Start()}
        $errorTask=$process.StandardError.ReadToEndAsync()
        if($null -ne $InputBytes){$process.StandardInput.BaseStream.Write($InputBytes,0,$InputBytes.Length);$process.StandardInput.Close()}
        $stream=New-Object IO.MemoryStream;$buffer=New-Object byte[] 8192
        while(($count=$process.StandardOutput.BaseStream.Read($buffer,0,$buffer.Length)) -gt 0){if($stream.Length+$count -gt $MaxBytes){$process.Kill();throw 'Process output byte budget exhausted'};$stream.Write($buffer,0,$count)}
        $process.WaitForExit();$stderr=$errorTask.Result
        return [pscustomobject]@{ExitCode=$process.ExitCode;Bytes=$stream.ToArray();Text=[Text.Encoding]::UTF8.GetString($stream.ToArray());Error=if($stderr.Length -gt 200){$stderr.Substring(0,200)}else{$stderr}}
    } finally {if($stream){$stream.Dispose()};$process.Dispose()}
}
function Invoke-ContextGit {param($Context,[string[]]$Arguments,[hashtable]$Environment=@{},[byte[]]$InputBytes,[switch]$AllowFailure,[int]$MaxBytes=67108864)
    $run=Invoke-LocalProcess $Context.Git $Arguments $Context.Project $Environment $InputBytes $MaxBytes
    if($run.ExitCode -ne 0 -and -not $AllowFailure){throw "Git operation failed ($($run.ExitCode)): $($run.Error)"};return $run
}
function New-SerializedContext {param([string]$UnityProjectRoot,[string]$AssetPath,[switch]$RequireGit)
    $project=ConvertTo-AgentFullPath ((Resolve-Path -LiteralPath $UnityProjectRoot).Path)
    foreach($name in @('Assets','Packages','ProjectSettings')){if(-not(Test-Path -LiteralPath (Join-Path $project $name) -PathType Container)){throw "Unity project missing $name"}}
    $ctx=[pscustomobject]@{Project=$project;Asset=$null;FullPath=$null;Git=$null;Repo=$null;RepoPath=$null;Prefix=$null}
    if($AssetPath){
        $full=if([IO.Path]::IsPathRooted($AssetPath)){[IO.Path]::GetFullPath($AssetPath)}else{[IO.Path]::GetFullPath((Join-Path $project $AssetPath))}
        $assets=[IO.Path]::GetFullPath((Join-Path $project 'Assets'))+[IO.Path]::DirectorySeparatorChar
        $full=Assert-AgentPathWithinRoot -Root (Join-Path $project 'Assets') -Path $full
        # Refuse reparse-point traversal so an Assets junction cannot escape the project.
        $cursor=$full;while($cursor.Length -gt $project.Length){if(Test-Path -LiteralPath $cursor){if((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Reparse-point asset paths are unsupported'}};$cursor=Split-Path $cursor -Parent}
        $ctx.FullPath=$full;$ctx.Asset=$full.Substring($project.Length+1).Replace('\','/')
    }
    $git=Get-Command git -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1
    if ($git) {
        $ctx.Git = $git.Source
        try { $run = Invoke-ContextGit $ctx @('rev-parse','--show-toplevel') -AllowFailure }
        catch [UnauthorizedAccessException], [ComponentModel.Win32Exception] {
            # A restricted shell can discover Git but deny its process pipes.
            if ($RequireGit) { throw }
            return $ctx
        }
        if ($run.ExitCode -eq 0) {
            $ctx.Repo = ConvertTo-AgentFullPath ($run.Text.Trim())
            $ctx.Prefix = if ($project.Length -eq $ctx.Repo.Length) { '' } else { $project.Substring($ctx.Repo.Length+1).Replace('\','/')+'/' }
            if ($ctx.Asset) { $ctx.RepoPath = $ctx.Prefix + $ctx.Asset }
        }
    }
    if($RequireGit -and -not $ctx.Repo){$reason=if($git){$run.Error}else{'Git executable unavailable'};throw "This workflow requires an accessible Git worktree: $reason"};return $ctx
}
function Resolve-ContextRevision {param($Context,[string]$Revision,[switch]$AllowUnborn)
    if(-not $Revision -or $Revision.StartsWith('-')){throw 'A revision must be a non-option Git revision'}
    $r=Invoke-ContextGit $Context @('rev-parse','--verify',"$Revision^{commit}") -AllowFailure
    if($r.ExitCode -ne 0){if($AllowUnborn -and $Revision -eq 'HEAD'){return $null};throw "Revision does not resolve to a commit: $($r.Error)"};return $r.Text.Trim()
}
function Get-AssetSnapshot {param($Context,[string]$Source='Worktree',[string]$Revision,[int]$MaxInputBytes=67108864)
    $bytes=$null;$sha=$null;$revisionId=$null
    if($Source -eq 'Worktree'){
        if(Test-Path -LiteralPath $Context.FullPath -PathType Leaf){$info=Get-Item -LiteralPath $Context.FullPath;if($info.Length -gt $MaxInputBytes){throw 'Input byte budget exhausted'};$bytes=[IO.File]::ReadAllBytes($Context.FullPath)}
    }else{
        if(-not $Context.Repo){throw 'Git is required for index and revision assets'}
        $spec=if($Source -eq 'Index'){':'+$Context.RepoPath}elseif($Source -match '^Stage[123]$'){':'+$Source.Substring(5)+':'+$Context.RepoPath}else{if($Revision){$revisionId=Resolve-ContextRevision $Context $Revision};if($revisionId){$revisionId+':'+$Context.RepoPath}else{$null}}
        if($spec){$blob=Invoke-ContextGit $Context @('rev-parse','--verify',$spec) -AllowFailure
            if($blob.ExitCode -eq 0){$sha=$blob.Text.Trim();$size=Invoke-ContextGit $Context @('cat-file','-s',$sha);if([long]$size.Text.Trim() -gt $MaxInputBytes){throw 'Input byte budget exhausted'};$bytes=(Invoke-ContextGit $Context @('cat-file','blob',$sha)).Bytes}
        }
    }
    $hash=$null;if($null -ne $bytes){$h=[Security.Cryptography.SHA256]::Create();try{$hash=([BitConverter]::ToString($h.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()};if(-not $sha -and $Context.Repo){$sha=(Invoke-ContextGit $Context @('hash-object','--stdin') @{} $bytes).Text.Trim()}}
    [pscustomobject]@{Bytes=$bytes;Identity=[ordered]@{kind=$Source.ToLowerInvariant();ref=if($Source -eq 'Worktree'){'working-tree'}elseif($Source -eq 'Index'){'index'}else{$Revision};revision=$revisionId;blobSha=$sha;sha256=$hash;exists=($null -ne $bytes)};Document=$null}
}
function Read-AssetSnapshot {param($Snapshot,[int]$MaxInputBytes=67108864,[int]$MaxDepth=64,[int]$MaxNodes=1000000)
    if($null -eq $Snapshot.Bytes){$Snapshot.Document=New-Object UnitySerialized.Document}else{$Snapshot.Document=[UnitySerialized.Reader]::Parse($Snapshot.Bytes,$MaxInputBytes,$MaxDepth,$MaxNodes)};return $Snapshot
}
function New-SerializedResult {param($Context,[string]$Operation)
    [ordered]@{serializedAnalysisVersion='1.0';success=$true;provider='offline-exact';operation=$Operation;projectPath=$Context.Project;assetPath=$Context.Asset;coverage='complete';warnings=@();errors=@();omissions=[ordered]@{groups=0;properties=0;files=0;values=0};groups=@()}
}
function Write-SerializedResult {param($Result,[int]$MaxOutputBytes=16384)
    # Remove whole records until the serialized envelope fits. Never cut JSON bytes.
    $Result['maxOutputBytes']=$MaxOutputBytes
    $Result.errors=@($Result.errors|Select-Object -First 20|ForEach-Object{if($_.Length -gt 200){$_.Substring(0,200)}else{$_}})
    $lost=Get-ValueOmissions $Result.groups
    if($Result.omissions.Contains('values')){$Result.omissions.values=$lost}
    if($lost -and $Result.coverage -eq 'complete'){$Result.coverage='partial'}
    while($true){if($Result.Contains('truncation')){$Result.truncation.omittedGroups=$Result.omissions.groups;$Result.truncation.omittedProperties=$Result.omissions.properties};if($Result.Contains('impactSummary')){$Result.impactSummary.coverage=$Result.coverage};$json=ConvertTo-Json -InputObject $Result -Depth 90 -Compress;$size=[Text.Encoding]::UTF8.GetByteCount($json);if($size -le $MaxOutputBytes){return $json}
        if($Result.referenceTargets.Count){$Result.referenceTargets=@($Result.referenceTargets|Select-Object -SkipLast 1);$Result.omissions.referenceTargets++}
        elseif($Result.branchReview.items.Count){$Result.branchReview.items=@($Result.branchReview.items|Select-Object -SkipLast 1);$Result.branchReview.omittedItems++}
        elseif($Result.affected.paths.Count){$Result.affected.paths=@($Result.affected.paths|Select-Object -SkipLast 1);$Result.affected.omittedPaths++}
        elseif($Result.matches.Count){$Result.matches=@($Result.matches|Select-Object -SkipLast 1);$Result.omissions.matches++}
        elseif($Result.Contains('groups') -and @($Result.groups).Count -gt 0){$groups=@($Result.groups);$last=$groups[-1];if($last.properties -and @($last.properties).Count -gt 1){$last.properties=@($last.properties|Select-Object -SkipLast 1);$Result.omissions.properties++;if($last.Contains('omittedProperties')){$last.omittedProperties++}}else{$Result.omissions.groups++;if($last.properties){$Result.omissions.properties+=@($last.properties).Count};$Result.groups=@($groups|Select-Object -SkipLast 1)}}
        elseif($Result.Contains('files') -and @($Result.files).Count -gt 0){$Result.files=@($Result.files|Select-Object -SkipLast 1);$Result.omissions.files++}
        elseif(@($Result.warnings).Count -gt 0){$Result.warnings=@($Result.warnings|Select-Object -SkipLast 1);$Result['omittedWarnings']=1+[int]$Result.omittedWarnings}
        elseif($Result.counts -is [array] -and $Result.counts.Count -gt 0){$Result.counts=@($Result.counts|Select-Object -SkipLast 1);$Result.omissions['classes']=1+[int]$Result.omissions.classes}
        else{throw 'Output budget too small for provenance envelope'}
        if($Result.coverage -eq 'complete'){$Result.coverage='partial'}
    }
}
function Get-ValueOmissions {param($Value)
    $count=0
    if($Value -is [Collections.IDictionary]){if($Value.Contains('truncated') -and $Value.truncated){$count++};foreach($entry in $Value.GetEnumerator()){$count+=Get-ValueOmissions $entry.Value}}
    elseif($Value -is [Collections.IEnumerable] -and $Value -isnot [string]){foreach($item in $Value){$count+=Get-ValueOmissions $item}}
    return $count
}
function Get-RecordIdentity {param($Record,$Document)
    $path=$Record.Name;$owner=$Record.Owner
    if($owner -and $Document.ByID.ContainsKey($owner)){$path=$Document.ByID[$owner].Name}
    $seen=@{};$cursor=if($owner){$owner}else{$Record.FileID}
    while($cursor -and -not $seen.ContainsKey($cursor)){
        $seen[$cursor]=$true;if(-not $Document.TransformByOwner.ContainsKey($cursor)){break};$transform=$Document.TransformByOwner[$cursor]
        if(-not $transform.Parent -or $transform.Parent -eq '0' -or -not $Document.ByID.ContainsKey($transform.Parent)){break}
        $cursor=$Document.ByID[$transform.Parent].Owner;if($cursor -and $Document.ByID.ContainsKey($cursor)){$path=$Document.ByID[$cursor].Name+'/'+$path}
        if($path.Length -gt 1000){$path=$path.Substring(0,1000);break}
    }
    if($path -and $path.Length -gt 1000){$path=$path.Substring(0,1000)}

    [ordered]@{fileID=$Record.FileID;classId=$Record.ClassID;class=$Record.Class;name=if($Record.Name -and $Record.Name.Length -gt 1000){$Record.Name.Substring(0,1000)}else{$Record.Name};objectPath=$path;owner=$Record.Owner;parent=$Record.Parent;stripped=$Record.Stripped;relationshipWarning=if($cursor -and $seen.ContainsKey($cursor) -and $Document.TransformByOwner.ContainsKey($cursor) -and $Document.TransformByOwner[$cursor].Parent -ne '0'){'cycle-or-unresolved-parent'}elseif($owner -and -not $Document.ByID.ContainsKey($owner)){'unresolved-owner'}else{$null}}
}
function Get-NodeValue {param($Node,$Document,[int]$MaxValueCharacters=1000,[int]$Depth=0)
    if($null -eq $Node){return [ordered]@{state='missing'}}
    if($Node.Kind -eq 'null'){return [ordered]@{state='null'}}
    if($Node.Map -and ($Node.Map.ContainsKey('m_MethodName') -or $Node.Map.ContainsKey('propertyPath'))){
        $event=$Node.Map.ContainsKey('m_MethodName');$value=[ordered]@{state=if($event){'event'}else{'prefab-override'}}
        $names=if($event){@('m_Target','m_MethodName','m_Mode','m_CallState','m_Arguments')}else{@('target','propertyPath','value','objectReference')}
        foreach($name in $names){if($Node.Map.ContainsKey($name)){
            if($name -eq 'm_Arguments'){
                $mode=[UnitySerialized.Reader]::Text($Node.Map['m_Mode']);$argumentName=switch($mode){'2'{'m_ObjectArgument'}'3'{'m_IntArgument'}'4'{'m_FloatArgument'}'5'{'m_StringArgument'}'6'{'m_BoolArgument'}default{$null}}
                if($argumentName -and $Node.Map[$name].Map.ContainsKey($argumentName)){$value.argument=Get-NodeValue $Node.Map[$name].Map[$argumentName] $Document $MaxValueCharacters}
            }
            else{$value[$name]=Get-NodeValue $Node.Map[$name] $Document $MaxValueCharacters}
        }};return $value
    }
    if($Node.Map -and $Node.Map.ContainsKey('fileID')){
        $id=[UnitySerialized.Reader]::Ref($Node);$guid=if($Node.Map.ContainsKey('guid')){[UnitySerialized.Reader]::Text($Node.Map['guid'])}else{$null}
        $v=[ordered]@{state='reference';fileID=$id};if($guid -and $guid -notmatch '^0+$'){$v.guid=$guid;$v.resolution='external'}elseif($id -eq '0'){$v.resolution='null'}else{$target=if($Document.ByID.ContainsKey($id)){$Document.ByID[$id]}else{$null};if($target){$v.resolution='local';$v.target=Get-RecordIdentity $target $Document}else{$v.resolution='unresolved'}};return $v
    }
    if($Node.Kind -eq 'sequence'){
        $items=@();$remaining=$MaxValueCharacters
        foreach($item in $Node.Items){if($Depth -ge 2){break};if($items.Count -ge 10 -or $remaining -le 0){break};$size=if($item.Kind -eq 'scalar'){([string]$item.Value).Length}else{32};$items+=,(Get-NodeValue $item $Document ([Math]::Max(1,[Math]::Min($remaining,100))) ($Depth+1));$remaining-=[Math]::Max(1,[Math]::Min($size,100))}
        $v=[ordered]@{state='sequence';count=$Node.Items.Count;items=$items;omittedItems=$Node.Items.Count-$items.Count};if($v.omittedItems){$v.truncated=$true};return $v
    }
    if($Node.Kind -eq 'mapping'){
        $keys=@($Node.Map.Keys|Sort-Object|Select-Object -First 20);return [ordered]@{state='mapping-summary';fieldCount=$Node.Map.Count;keys=$keys;omittedFieldValues=$Node.Map.Count;truncated=($Node.Map.Count -gt 0)}
    }
    $text=[UnitySerialized.Reader]::Text($Node);$truncated=$text.Length -gt $MaxValueCharacters
    $value=if($Node.Kind -eq 'scalar'){$Node.Value}else{$text};if($truncated){$value=$text.Substring(0,$MaxValueCharacters)}
    $v=[ordered]@{state=$Node.Kind;value=$value};if($Node.Kind -eq 'scalar' -and $Node.Spelling -ne [string]$value){$v.spelling=if($Node.Spelling.Length -gt $MaxValueCharacters){$Node.Spelling.Substring(0,$MaxValueCharacters)}else{$Node.Spelling}};if($truncated){$v.truncated=$true;$v.originalCharacters=$text.Length};return $v
}
function Test-SelectedRecord {param($Record,$Query)
    if($Query.identities){$matched=$false;foreach($identity in $Query.identities){if($identity -is [string]){if($Record.FileID -ceq $identity){$matched=$true}}elseif($Record.FileID -ceq [string]$identity.fileID -and (-not $identity.classId -or $Record.ClassID -ceq [string]$identity.classId)){$matched=$true}};if(-not $matched){return $false}}
    if($Query.componentClasses -and $Record.Class -notin @($Query.componentClasses) -and $Record.ClassID -notin @($Query.componentClasses)){return $false};return $true
}
function Test-SelectedField {param([string]$Path,$Query)
    if(-not $Query.fieldPaths){return $Path -notin @('m_ObjectHideFlags','m_EditorHideFlags','serializedVersion')};foreach($field in $Query.fieldPaths){if($Path -eq $field -or $Path.StartsWith($field+'.',[StringComparison]::Ordinal) -or $Path.StartsWith($field+'[',[StringComparison]::Ordinal)){return $true}};return $false
}
function Get-ProjectedFields {param($Record,$Query)
    $fields=@{};foreach($key in $Record.Fields.Keys){if(Test-SelectedField $key $Query){$node=$Record.Fields[$key];if($Query.projections -and -not $Query.fieldPaths){$match=('properties' -in $Query.projections) -or ('references' -in $Query.projections -and $node.Map -and $node.Map.ContainsKey('fileID')) -or ('events' -in $Query.projections -and $key.Contains('.m_PersistentCalls.m_Calls')) -or ('overrides' -in $Query.projections -and $key.StartsWith('m_Modification'));if(-not $match){continue}};$fields[$key]=$node}}
    if('references' -in $Query.projections -and -not $Query.fieldPaths){foreach($entry in [UnitySerialized.Reader]::References($Record).GetEnumerator()){$fields[$entry.Key]=$entry.Value}}
    foreach($path in $Query.fieldPaths){if(-not @($fields.Keys|Where-Object { $_ -eq $path -or $_.StartsWith($path+'.',[StringComparison]::Ordinal) -or $_.StartsWith($path+'[',[StringComparison]::Ordinal) }).Count){$fields[$path]=[UnitySerialized.Reader]::Select($Record,$path)}};return $fields
}
function Get-AssetInspection {param($Context,$Snapshot,$Query,[int]$MaxGroups=50,[int]$MaxPropertiesPerGroup=20,[int]$MaxValueCharacters=1000)
    $r=New-SerializedResult $Context 'inspect';$r.source=$Snapshot.Identity;$r.warnings=@($Snapshot.Document.Warnings);if(-not $Snapshot.Document.Complete){$r.coverage='incomplete';$r.success=$false}
    $r.totalObjects=$Snapshot.Document.Objects.Count;$r.counts=@($Snapshot.Document.Objects|Group-Object Class|ForEach-Object{[ordered]@{class=$_.Name;count=$_.Count}})
    $selected=@($Snapshot.Document.Objects|Where-Object {Test-SelectedRecord $_ $Query});$r.selectedObjects=$selected.Count
    foreach($o in $selected){if(@($r.groups).Count -ge $MaxGroups){$r.omissions.groups++;continue};$identity=Get-RecordIdentity $o $Snapshot.Document;$properties=@();$detail=$Query.fieldPaths -or $Query.projections
        if($detail){$fields=Get-ProjectedFields $o $Query;foreach($field in @($fields.Keys|Sort-Object)){
            $node=$fields[$field]
            if($Query.projections -and -not $Query.fieldPaths){$match=('properties' -in $Query.projections) -or ('references' -in $Query.projections -and $node.Map -and $node.Map.ContainsKey('fileID')) -or ('events' -in $Query.projections -and $field.Contains('.m_PersistentCalls.m_Calls')) -or ('overrides' -in $Query.projections -and $field -match '^m_Modification');if(-not $match){continue}}
            if($properties.Count -ge $MaxPropertiesPerGroup){$r.omissions.properties++;continue}
            $value=Get-NodeValue $node $Snapshot.Document $MaxValueCharacters;$properties+=,[ordered]@{property=$field;data=$value}
        }}
        $r.groups+=,[ordered]@{object=$identity;component=$o.Class;objectPath=$identity.objectPath;fieldCount=$o.Fields.Count;properties=$properties}
    };if($r.omissions.groups -or $r.omissions.properties){if($r.coverage -eq 'complete'){$r.coverage='partial'}};return $r
}
function Test-TransformNoise {param($Record,[string]$Field,$Left,$Right,[double]$Tolerance)
    if($Tolerance -le 0 -or $Record.Class -notin @('Transform','RectTransform') -or $Field -notmatch '^m_Local(Position|Rotation|Scale|EulerAnglesHint)(\.|$)' -or $null -eq $Left -or $null -eq $Right){return $false}
    if($Left.Kind -eq 'mapping' -and $Right.Kind -eq 'mapping'){
        if(((@($Left.Map.Keys|Sort-Object)) -join ',') -cne ((@($Right.Map.Keys|Sort-Object)) -join ',')){return $false};foreach($key in $Left.Map.Keys){if(-not(Test-TransformNoise $Record $Field $Left.Map[$key] $Right.Map[$key] $Tolerance)){return $false}};return $true
    };if($Left.Value -isnot [decimal] -or $Right.Value -isnot [decimal]){return $false};return [Math]::Abs([double]$Left.Value-[double]$Right.Value) -le $Tolerance
}
function Get-AssetComparison {param($Context,$Before,$After,$Query,[int]$MaxGroups=50,[int]$MaxPropertiesPerGroup=20,[int]$MaxValueCharacters=1000,[double]$NumericTolerance=0,[hashtable]$IdentityMatches=@{})
    $r=New-SerializedResult $Context 'diff';$r.baseline=$Before.Identity;$r.candidate=$After.Identity;$r.cliVersion=$null;$r.totalChanges=0;$r.counts=[ordered]@{added=0;removed=0;modified=0};$r.suppressedChanges=0;$r.opaquePrefabOverrideGroups=0
    $r.warnings=@($Before.Document.Warnings)+@($After.Document.Warnings)
    if(-not $Before.Document.Complete -or -not $After.Document.Complete){$r.coverage='incomplete';$r.success=$false}
    $left=@{};$right=@{};foreach($o in $Before.Document.Objects){$key=$o.ClassID+':'+$o.FileID;if($IdentityMatches.ContainsKey($key)){$key=$IdentityMatches[$key]};$left[$key]=$o};foreach($o in $After.Document.Objects){$right[$o.ClassID+':'+$o.FileID]=$o}
    $churn=$false
    foreach($key in @(@($left.Keys)+@($right.Keys)|Sort-Object -Unique)){
        $a=$left[$key];$b=$right[$key];$o=if($b){$b}else{$a};if(-not(Test-SelectedRecord $o $Query)){continue};$doc=if($b){$After.Document}else{$Before.Document};$identity=Get-RecordIdentity $o $doc;$changes=@();$kind=if(-not $a){'added'}elseif(-not $b){'removed'}else{'modified'}
        if(-not $a -or -not $b){$churn=$true;$changes+=,[ordered]@{property='<object>';kind=$kind;before=if($a){[ordered]@{state='object';fieldCount=$a.Fields.Count}}else{Get-NodeValue $null $Before.Document};after=if($b){[ordered]@{state='object';fieldCount=$b.Fields.Count}}else{Get-NodeValue $null $After.Document}}}
        else{$af=Get-ProjectedFields $a $Query;$bf=Get-ProjectedFields $b $Query;foreach($field in @(@($af.Keys)+@($bf.Keys)|Sort-Object -Unique)){
            $av=$af[$field];$bv=$bf[$field];if([UnitySerialized.Reader]::Canonical($av) -ceq [UnitySerialized.Reader]::Canonical($bv)){continue};if(Test-TransformNoise $o $field $av $bv $NumericTolerance){$r.suppressedChanges++;continue}
            $change=[ordered]@{property=$field;kind='modified';before=Get-NodeValue $av $Before.Document $MaxValueCharacters;after=Get-NodeValue $bv $After.Document $MaxValueCharacters}
            if($field -match '(m_Calls|m_Modifications)\[\d+\]'){$change.sequence='ordered listener/override record; insertions may shift later indices';$change.sequenceChange='indexed-record-edit'}
            if(($av -and $av.Kind -eq 'sequence') -or ($bv -and $bv.Kind -eq 'sequence')){$change.sequence='ordered replacement; overlapping edits require review';$change.beforeCount=if($av.Items){$av.Items.Count}else{0};$change.afterCount=if($bv.Items){$bv.Items.Count}else{0};$change.sequenceChange=if($change.beforeCount -lt $change.afterCount){'insertion-or-replacement'}elseif($change.beforeCount -gt $change.afterCount){'removal-or-replacement'}elseif((@($av.Items|ForEach-Object{[UnitySerialized.Reader]::Canonical($_)}|Sort-Object) -join [char]0) -ceq (@($bv.Items|ForEach-Object{[UnitySerialized.Reader]::Canonical($_)}|Sort-Object) -join [char]0)){'reordering'}else{'replacement'}}
            $changes+=,$change
        }}
        $r.totalChanges+=$changes.Count;$r.counts[$kind]+=$changes.Count;if(-not $changes.Count){continue}
        if($r.groups.Count -ge $MaxGroups){$r.omissions.groups++;$r.omissions.properties+=$changes.Count;continue};$r.omissions.properties+=[Math]::Max(0,$changes.Count-$MaxPropertiesPerGroup)
        $r.groups+=,[ordered]@{object=$identity;owner=$identity.owner;objectPath=$identity.objectPath;component=$o.Class;confidence='exact-fileID-classID';changeCount=$changes.Count;prefabInstanceOverride=($o.Class -eq 'PrefabInstance');opaquePrefabOverride=$false;properties=@($changes|Select-Object -First $MaxPropertiesPerGroup);omittedProperties=[Math]::Max(0,$changes.Count-$MaxPropertiesPerGroup)}
    }
    if($churn){$r.warnings+='Unmatched identities are additions/removals; identity churn may represent recreated objects.'}
    $r.truncation=[ordered]@{maxGroups=$MaxGroups;maxPropertiesPerGroup=$MaxPropertiesPerGroup;omittedGroups=$r.omissions.groups;omittedProperties=$r.omissions.properties;cliValueTruncations=0}
    foreach($group in $r.groups){foreach($property in $group.properties){$property.label=$null;$property.prefabInstanceOverride=$group.prefabInstanceOverride;$property.opaquePrefabOverride=$false;$property.valueTruncated=((Get-ValueOmissions $property.before)+(Get-ValueOmissions $property.after)) -gt 0;$property.occurrences=1}}
    if($r.coverage -eq 'complete' -and ($r.omissions.groups -or $r.omissions.properties)){$r.coverage='partial'}
    if($r.coverage -eq 'incomplete'){$r.knownChanges=$r.totalChanges;$r.totalChanges=$null};return $r
}
function Get-ChangedAssetPaths {param($Context,[string]$Source,[string]$FromRef='HEAD',[string]$ToRef)
    $from=Resolve-ContextRevision $Context $FromRef -AllowUnborn
    $scope=if($Context.Prefix){':(top,literal)'+$Context.Prefix.TrimEnd('/')}else{':(top)'}
    if($Source -eq 'Revision'){$to=Resolve-ContextRevision $Context $ToRef;$args=@('diff','--no-relative','--name-status','-z','-M',$from,$to,'--',$scope)}
    elseif($Source -eq 'Index'){$args=@('diff','--cached','--no-relative','--name-status','-z','-M');if($from){$args+=,$from};$args+=@('--',$scope)}
    elseif($from){$args=@('diff','--no-relative','--name-status','-z','-M',$from,'--',$scope)}
    else{$args=@('ls-files','--full-name','--cached','-z','--',$scope)}
    $tokens=(Invoke-ContextGit $Context $args).Text.Split([char]0);$files=@()
    for($i=0;$i -lt $tokens.Length-1;$i++){
        if(-not $from -and $Source -eq 'Worktree'){$status='A';$path=$tokens[$i]}else{$status=$tokens[$i];$i++;$path=$tokens[$i]};$old=$null
        if($status.StartsWith('R') -or $status.StartsWith('C')){$old=$path;$i++;$path=$tokens[$i]}
        if($path.StartsWith($Context.Prefix,[StringComparison]::Ordinal)){$files+=,[ordered]@{path=$path.Substring($Context.Prefix.Length);status=$status;previousPath=if($old){$old.Substring($Context.Prefix.Length)}else{$null}}}
    }
    if($Source -eq 'Worktree'){$untracked=(Invoke-ContextGit $Context @('ls-files','--full-name','--others','--exclude-standard','-z','--',$scope)).Text.Split([char]0);foreach($path in $untracked){if($path){$files+=,[ordered]@{path=$path.Substring($Context.Prefix.Length);status='?';previousPath=$null}}}}
    return @($files|Sort-Object {$_.path} -Unique -CaseSensitive)
}
function Get-ContextQuery {param([string]$QueryJson,[string]$QueryJsonPath,[switch]$AllowFocused)
    if($QueryJson -and $QueryJsonPath){throw 'Use QueryJson or QueryJsonPath, not both'}
    if($QueryJsonPath){if((Get-Item -LiteralPath $QueryJsonPath).Length -gt 65536){throw 'Query exceeds 64 KiB'};$QueryJson=[IO.File]::ReadAllText($QueryJsonPath)}
    if($QueryJson){
        if([Text.Encoding]::UTF8.GetByteCount($QueryJson) -gt 65536){throw 'Query exceeds 64 KiB'}
        if(-not $QueryJson.TrimStart().StartsWith('{')){throw 'Query must be a JSON object'}
        # Unity names can be ISO timestamps and must match their literal spelling.
        $query=$QueryJson | ConvertFrom-Json -DateKind String
        $allowed=@('identities','componentClasses','fieldPaths','projections','limits')
        $modes=@('callback','prefabSources','objectNames')
        if($AllowFocused){$allowed+=$modes}
        foreach($name in $query.PSObject.Properties.Name){if($name -notin $allowed -or ($name -in $modes -and $name -cnotin $allowed)){throw 'Unsupported query field'}}
        $focused=@($query.PSObject.Properties.Name | Where-Object {$_ -cin $modes})
        if($focused.Count){
            if($focused.Count -ne 1 -or @($query.PSObject.Properties.Name | Where-Object {$_ -cnotin @($focused[0],'limits')}).Count){throw 'A focused query accepts only one mode and optional limits'}
            $selector=$query.($focused[0])
            if($focused[0] -ceq 'objectNames'){
                if($selector -isnot [array] -or $selector.Count -lt 1 -or $selector.Count -gt 100){
                    throw 'objectNames requires an array of 1 to 100 names'
                }
                foreach($name in $selector){
                    if($name -isnot [string] -or [string]::IsNullOrEmpty($name)){throw 'Expected non-empty GameObject names'}
                }
                return $query
            }
            if($selector -isnot [pscustomobject]){throw 'Focused query selector must be an object'}
            $fields=if($focused[0] -ceq 'callback'){@('ownerName','sourceFileID','method')}else{@('instanceFileID','guid')}
            foreach($property in $selector.PSObject.Properties){
                if($property.Name -cnotin $fields -or $property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)){throw 'Invalid focused query selector'}
                if($property.Name -in @('sourceFileID','instanceFileID') -and $property.Value -cnotmatch '^-?[0-9]+$'){throw 'A fileID selector must be a signed decimal string'}
                if($property.Name -ceq 'guid' -and $property.Value -cnotmatch '^[0-9a-fA-F]{32}$'){throw 'A GUID selector must contain 32 hexadecimal digits'}
            }
            if($focused[0] -ceq 'callback' -and -not ($selector.ownerName -or $selector.sourceFileID)){throw 'Callback selection requires ownerName or sourceFileID'}
        }
        foreach($projection in $query.projections){if($projection -notin @('properties','references','events','overrides')){throw 'Unsupported projection'}}
        return $query
    };return [pscustomobject]@{}
}
function Get-QueryLimits {param($Query,[int]$MaxGroups,[int]$MaxPropertiesPerGroup,[int]$MaxValueCharacters,[int]$MaxOutputBytes)
    $limits=@{MaxGroups=$MaxGroups;MaxPropertiesPerGroup=$MaxPropertiesPerGroup;MaxValueCharacters=$MaxValueCharacters;MaxOutputBytes=$MaxOutputBytes}
    if($Query.limits){foreach($property in $Query.limits.PSObject.Properties){if(-not $limits.ContainsKey($property.Name)){throw 'Unsupported query limit'};$value=[int]$property.Value;$minimum=if($property.Name -eq 'MaxOutputBytes'){2048}else{1};if($value -lt $minimum -or $value -gt $limits[$property.Name]){throw 'Query limits may only narrow command limits within allowed ranges'};$limits[$property.Name]=$value}}
    return $limits
}
function Get-SerializedCli {param($Context,[string]$UnityCliPath)
    $r=New-SceneCliState $Context.Project $UnityCliPath
    Initialize-SceneCliManifest $r $Context.Project
    foreach($op in @('diff','conflicts','explain')){[void](Test-SceneCliOperation $r $op $Context.Project)}
    return $r
}
function Get-CliSnapshotDiff {param($Context,$Before,$After,$Cli)
    $r=[pscustomobject]@{Used=$false;Matches=@{};Labels=@{};Warnings=@();Truncations=0}
    if(-not $Cli.Path -or -not $Cli.Operations['diff'] -or -not $Before.Document.Complete -or -not $After.Document.Complete){return $r}
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('unity-scene-context-git-'+[Guid]::NewGuid().ToString('N'))
    try{
        [void](New-Item -ItemType Directory -Path $temp)
        # CLI 1.1 ignores Git's alternate object location when resolving revisions.
        $gitDir=Join-Path $temp '.git'
        $snapshotContext=@{Git=$Context.Git;Project=$temp}
        $envs=@{GIT_DIR=$gitDir;GIT_COMMON_DIR=$gitDir;GIT_WORK_TREE=$temp;GIT_OBJECT_DIRECTORY=(Join-Path $gitDir 'objects');GIT_ALTERNATE_OBJECT_DIRECTORIES='';GIT_INDEX_FILE=(Join-Path $gitDir 'index');GIT_AUTHOR_NAME='Unity Context';GIT_AUTHOR_EMAIL='context@invalid';GIT_COMMITTER_NAME='Unity Context';GIT_COMMITTER_EMAIL='context@invalid'}
        [void](Invoke-ContextGit $snapshotContext @('init','--quiet','--template=','--object-format=sha1') $envs)
        $commits=@()
        foreach($snapshot in @($Before,$After)){
            [void](Invoke-ContextGit $snapshotContext @('read-tree','--empty') $envs)
            if($null -ne $snapshot.Bytes){$blob=(Invoke-ContextGit $snapshotContext @('hash-object','-w','--stdin') $envs $snapshot.Bytes).Text.Trim();[void](Invoke-ContextGit $snapshotContext @('update-index','--add','--cacheinfo','100644',$blob,$Context.Asset) $envs)}
            $tree=(Invoke-ContextGit $snapshotContext @('write-tree') $envs).Text.Trim();$commits+=,(Invoke-ContextGit $snapshotContext @('commit-tree',$tree) $envs ([Text.Encoding]::UTF8.GetBytes("context snapshot`n"))).Text.Trim()
        }
        $run=Invoke-SceneCliProcess $Cli.Path @('vcs','diff',$Context.Asset,'--from',$commits[0],'--to',$commits[1],'--format','json','--non-interactive') $temp -Environment $envs -TimeoutMilliseconds 30000 -MaxBytes 67108864
        $data=Read-SceneCliEnvelope $run $Cli 'diff';Assert-SceneCliVcsData $data 'diff';$Cli.OperationStates['diff']='validated'
        foreach($change in @($data.changes)){
            if(-not $change.object){continue};$key=[string]$change.object.classId+':'+[string]$change.object.anchor
            $r.Labels[$key]=[pscustomobject]@{confidence=[string]$change.confidence;hierarchyPath=[string]$change.hierarchyPath}
            # Accept changed-ID matches only when explicit paired identities are supplied.
            $from=$change.fromObject;$to=$change.toObject
            if($from -and $to){
                $fromAnchor=[string]$from.anchor;$toAnchor=[string]$to.anchor
                if(-not $Before.Document.ByID.ContainsKey($fromAnchor) -or -not $After.Document.ByID.ContainsKey($toAnchor) -or $Before.Document.ByID[$fromAnchor].ClassID -ne $from.classId -or $After.Document.ByID[$toAnchor].ClassID -ne $to.classId){throw 'CLI paired identity does not match exact snapshots'}
            }
            if($from -and $to -and $change.confidence -notmatch 'uncertain|ambiguous'){$r.Matches[([string]$from.classId+':'+[string]$from.anchor)]=[string]$to.classId+':'+[string]$to.anchor}
            # beta.9/beta.11 expose the candidate identity with previous name/path,
            # not paired anchors. Recover only a unique baseline identity nominated
            # by that CLI match; repeated components remain explicitly unmatched.
            $anchor=[string]$change.object.anchor
            if($After.Document.ByID.ContainsKey($anchor) -and -not $Before.Document.ByID.ContainsKey($anchor) -and $change.change -eq 'changed' -and $change.confidence -in @('exact','likely')){
                $target=$After.Document.ByID[$anchor];$priorPath=if($change.previousHierarchyPath){[string]$change.previousHierarchyPath}else{[string]$change.hierarchyPath}
                $priorName=if($change.previousName){[string]$change.previousName}else{$target.Name}
                $candidates=@($Before.Document.Objects|Where-Object{
                    $_.ClassID -eq $target.ClassID -and
                    (( $priorPath -and (Get-RecordIdentity $_ $Before.Document).objectPath -ceq $priorPath) -or (-not $priorPath -and $priorName -and $_.Name -ceq $priorName)) -and
                    ([UnitySerialized.Reader]::Canonical($_.Fields['m_Script']) -ceq [UnitySerialized.Reader]::Canonical($target.Fields['m_Script']))
                })
                if($candidates.Count -eq 1){$oldKey=$candidates[0].ClassID+':'+$candidates[0].FileID;if(-not $r.Matches.ContainsKey($oldKey) -and $key -notin @($r.Matches.Values)){$r.Matches[$oldKey]=$key;if($change.confidence -eq 'likely'){$r.Warnings+='CLI likely identity match used; inspect identity uncertainty before relying on object continuity.'}}}
                else{$r.Warnings+='CLI attribution could not uniquely recover a baseline identity; additions/removals retained.'}
            }
            foreach($v in @($change.values)){if($v.truncated){$r.Truncations++}}
        }
        if($data.valuesTruncated -and $r.Truncations -eq 0){$r.Truncations=1}
        if($r.Truncations){$r.Warnings+='CLI value truncation detected; exact snapshots supply property values.'}
        if($data.uncertainMatches){$r.Warnings+='CLI reported uncertain identity matches; exact anchors or uniquely nominated likely matches are used.'}
        $r.Used=$true
    }catch{$r.Matches=@{};$r.Labels=@{};$r.Used=$false;if($Cli.OperationStates['diff'] -ne 'failed'){$Cli.OperationStates['diff']='incompatible'};$r.Warnings+='CLI snapshot comparison unavailable or incompatible; exact identity comparison used. '+$_.Exception.Message}
    finally{if($temp -and (Test-Path -LiteralPath $temp)){$root=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar;$full=[IO.Path]::GetFullPath($temp);if($full.StartsWith($root,(Get-AgentPathComparison))){Remove-Item -LiteralPath $full -Recurse -Force}}}
    return $r
}
function Add-CliConflictContext {param($Context,$Cli,$Result)
    $op=if($Context.Asset){'explain'}else{'conflicts'}
    if(-not $Cli.Path -or -not $Cli.Operations[$op]){return}
    $warningCount=$Cli.Warnings.Count
    try{
        $args=@('vcs',$op);if($Context.Asset){$args+=,$Context.Asset};$args+=@('--format','json','--non-interactive')
        $run=Invoke-SceneCliProcess $Cli.Path $args $Context.Project -TimeoutMilliseconds 30000
        $data=Read-SceneCliEnvelope $run $Cli $op;Assert-SceneCliVcsData $data $op;$Cli.OperationStates[$op]='validated'
        # CLI eligibility describes tool support only. Exact stage values remain the evidence.
        if($data.mergeEligible -is [bool]){$Result.mergeEligible=$data.mergeEligible}
        if(-not $Context.Asset){foreach($entry in @($data.conflicts)+@($data.files)){
            if($null -eq $entry -or $null -eq $entry.mergeEligible){continue};$path=if($entry.path){[string]$entry.path}else{[string]$entry.assetPath}
            foreach($file in $Result.files){if($path -ceq $file.path -or $path -ceq ($Context.Prefix+$file.path)){$file.mergeEligible=[bool]$entry.mergeEligible}}
        }}
        $Result.cliContext=[ordered]@{operation=$op;eligibilityMeaning='tool eligibility, not proof of resolution';snapshotEvidence='Git stages above'}
    }catch{if($Cli.OperationStates[$op] -ne 'failed'){$Cli.OperationStates[$op]='incompatible'};$Result.warnings+='CLI conflict context unavailable or incompatible; exact Git stages used. '+$_.Exception.Message}
    $Result.warnings+=@($Cli.Warnings | Select-Object -Skip $warningCount);$Result.cliNotifications=$Cli.Notifications
}
. (Join-Path $PSScriptRoot 'unity-review-context.ps1')
. (Join-Path $PSScriptRoot 'unity-focused-inspection.ps1')
Export-ModuleMember -Function *
