<#
.SYNOPSIS
Returns a bounded semantic summary of one saved Unity scene or prefab diff.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
    [Parameter(Mandatory=$true)][string]$AssetPath,
    [ValidateSet('Worktree','Index')][string]$Source='Worktree',
    [ValidateRange(1,500)][int]$MaxGroups=50,
    [ValidateRange(1,500)][int]$MaxPropertiesPerGroup=20,
    [ValidateRange(0.000000001,1.0)][double]$NumericTolerance=0.00001,
    [switch]$IncludeImpactSummary,
    [string]$UnityCliPath
)

$ErrorActionPreference='Stop'
$contractPath=Join-Path $PSScriptRoot '..\references\unity-cli-dependency.json'
$temporaryObjectDirectory=$null

function FullPath([string]$Path){[IO.Path]::GetFullPath($Path).TrimEnd('\','/')}
function PropertyValue($Object,[string[]]$Names){
    if($null -eq $Object){return $null}
    foreach($name in $Names){$property=$Object.PSObject.Properties[$name];if($null -ne $property){return $property.Value}}
    return $null
}
function TextValue($Value){
    if($null -eq $Value){return $null}
    if($Value -is [string]){return $Value}
    if($Value -is [bool]){return $Value.ToString().ToLowerInvariant()}
    if($Value -is [ValueType]){return [Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture)}
    return ($Value|ConvertTo-Json -Depth 20 -Compress)
}
function Resolve-Executable([string]$Explicit,[string]$CommandName,[string]$MissingMessage){
    if($Explicit){
        if(-not(Test-Path -LiteralPath $Explicit -PathType Leaf)){throw "$CommandName path does not identify a file: $Explicit"}
        return FullPath((Resolve-Path -LiteralPath $Explicit).Path)
    }
    $commands=@(Get-Command $CommandName -CommandType Application -All -ErrorAction SilentlyContinue|Select-Object -ExpandProperty Source -Unique)
    if($commands.Count -eq 0){throw $MissingMessage}
    if($commands.Count -gt 1){throw "More than one $CommandName executable is on PATH. Candidates: $($commands -join ', ')"}
    return FullPath($commands[0])
}
function Quote-Argument([string]$Argument){
    if($null -eq $Argument){return '""'}
    return '"'+($Argument -replace '(\\*)"','$1$1\"' -replace '(\\+)$','$1$1')+'"'
}
function Invoke-Process([string]$File,[string[]]$Arguments,[string]$WorkingDirectory,[hashtable]$Environment=@{},[string]$StandardInput=$null){
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$File;$start.WorkingDirectory=$WorkingDirectory;$start.UseShellExecute=$false
    $start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true;$start.CreateNoWindow=$true
    if($null -ne $StandardInput){$start.RedirectStandardInput=$true}
    $start.Arguments=($Arguments|ForEach-Object{Quote-Argument $_}) -join ' '
    $process=New-Object Diagnostics.Process;$process.StartInfo=$start
    $previousEnvironment=@{}
    try{
        foreach($entry in $Environment.GetEnumerator()){$key=[string]$entry.Key;$previousEnvironment[$key]=[Environment]::GetEnvironmentVariable($key,'Process');[Environment]::SetEnvironmentVariable($key,[string]$entry.Value,'Process')}
        if(-not$process.Start()){throw 'The process did not start.'}
    }catch{throw "Could not execute $File. Check access permissions and executable conflicts. $($_.Exception.Message)"}
    finally{foreach($entry in $previousEnvironment.GetEnumerator()){[Environment]::SetEnvironmentVariable([string]$entry.Key,$entry.Value,'Process')}}
    if($null -ne $StandardInput){$process.StandardInput.Write($StandardInput);$process.StandardInput.Close()}
    $stdout=$process.StandardOutput.ReadToEnd();$stderr=$process.StandardError.ReadToEnd();$process.WaitForExit()
    [pscustomobject]@{ExitCode=$process.ExitCode;StdOut=$stdout;StdErr=$stderr}
}
function Invoke-Git([string]$Git,[string[]]$Arguments,[string]$WorkingDirectory,[hashtable]$Environment=@{},[string]$StandardInput=$null,[switch]$AllowFailure){
    $run=Invoke-Process $Git $Arguments $WorkingDirectory $Environment $StandardInput
    if(-not$AllowFailure -and $run.ExitCode -ne 0){throw "Git failed with exit code $($run.ExitCode): $($run.StdErr.Trim())"}
    return $run
}
function Parse-StrictNumber([object]$Value){
    $text=TextValue $Value
    if($null -eq $text -or $text -notmatch '^\s*[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?\s*$'){return $null}
    return [double]::Parse($text,[Globalization.CultureInfo]::InvariantCulture)
}
function Parse-UnityVector([object]$Value){
    $text=TextValue $Value
    if($null -eq $text -or $text -notmatch '^\s*\{\s*([xyzw]:\s*[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?\s*)(,\s*[xyzw]:\s*[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?\s*){1,3}\}\s*$'){return $null}
    $pairs=[regex]::Matches($text,'([xyzw]):\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)')
    $keys=@();$values=@()
    foreach($pair in $pairs){$keys+=$pair.Groups[1].Value;$values+=[double]::Parse($pair.Groups[2].Value,[Globalization.CultureInfo]::InvariantCulture)}
    if((@($keys|Select-Object -Unique)).Count -ne $keys.Count){return $null}
    return [pscustomobject]@{Keys=$keys;Values=$values}
}
function Equivalent([string]$Property,[object]$Left,[object]$Right,[double]$Tolerance){
    if($null -eq $Left -and $null -eq $Right){return $true}
    if($null -eq $Left -or $null -eq $Right){return $false}
    $leftText=TextValue $Left;$rightText=TextValue $Right
    if([string]::Equals($leftText,$rightText,[StringComparison]::Ordinal)){return $true}
    $leftNumber=Parse-StrictNumber $Left;$rightNumber=Parse-StrictNumber $Right
    if($null -ne $leftNumber -and $null -ne $rightNumber){return [Math]::Abs($leftNumber-$rightNumber) -le $Tolerance}
    $a=Parse-UnityVector $Left;$b=Parse-UnityVector $Right
    if($null -eq $a -or $null -eq $b -or $a.Keys.Count -ne $b.Keys.Count){return $false}
    if(($a.Keys -join ',') -ne ($b.Keys -join ',')){return $false}
    $lower=$Property.ToLowerInvariant()
    if($a.Values.Count -eq 4 -and ($lower.Contains('rotation') -or $lower.Contains('quaternion'))){
        $direct=$true;$negated=$true
        for($i=0;$i -lt 4;$i++){$direct=$direct -and ([Math]::Abs($a.Values[$i]-$b.Values[$i]) -le $Tolerance);$negated=$negated -and ([Math]::Abs($a.Values[$i]+$b.Values[$i]) -le $Tolerance)}
        return $direct -or $negated
    }
    if($a.Values.Count -eq 3 -and ($lower.Contains('euler') -or $lower.Contains('rotation'))){
        for($i=0;$i -lt 3;$i++){$delta=[Math]::Abs((($a.Values[$i]-$b.Values[$i]+180)%360+360)%360-180);if($delta -gt $Tolerance){return $false}}
        return $true
    }
    for($i=0;$i -lt $a.Values.Count;$i++){if([Math]::Abs($a.Values[$i]-$b.Values[$i]) -gt $Tolerance){return $false}}
    return $true
}
function ChangeKind([string]$Kind){if($Kind -match 'add|create'){return 'added'}elseif($Kind -match 'remove|delete'){return 'removed'}else{return 'modified'}}
function Identity($Value){
    if($null -eq $Value){return $null}
    [pscustomobject]@{anchor=PropertyValue $Value @('anchor');classId=PropertyValue $Value @('classId');class=TextValue(PropertyValue $Value @('class'));name=TextValue(PropertyValue $Value @('name'));stripped=[bool](PropertyValue $Value @('stripped'));readable=[bool](PropertyValue $Value @('readable'))}
}
function Collect-CliChanges($Data,[Collections.Generic.List[object]]$Output){
    foreach($change in @(PropertyValue $Data @('changes'))){
        if($null -eq $change){continue}
        $object=Identity(PropertyValue $change @('object'));$owner=Identity(PropertyValue $change @('owner'))
        $hierarchyPath=TextValue(PropertyValue $change @('hierarchyPath'));$component=if($object -and $object.class){$object.class}else{'<object>'}
        $objectPath=if($hierarchyPath){$hierarchyPath}elseif($object -and $object.name){$object.name}else{'<asset>'}
        $kind=ChangeKind(TextValue(PropertyValue $change @('change')));$prefabInstance=[bool](PropertyValue $change @('prefabInstance'))
        $confidence=TextValue(PropertyValue $change @('confidence'));$values=@(PropertyValue $change @('values'))
        if($values.Count -eq 0){
            $Output.Add([pscustomobject]@{objectPath=$objectPath;component=$component;property='<object>';label=$null;kind=$kind;before=$null;after=$null;prefabInstanceOverride=$prefabInstance;opaquePrefabOverride=$false;valueTruncated=$false;confidence=$confidence;object=$object;owner=$owner})
            continue
        }
        foreach($value in $values){
            $property=TextValue(PropertyValue $value @('field','propertyPath'));if(-not$property){$property='<object>'}
            $label=TextValue(PropertyValue $value @('label'));$truncated=[bool](PropertyValue $value @('truncated'))
            $opaque=$prefabInstance -and ($property -eq 'm_Modification' -or $label -eq 'prefab overrides')
            $Output.Add([pscustomobject]@{objectPath=$objectPath;component=$component;property=$property;label=$label;kind=$kind;before=PropertyValue $value @('from');after=PropertyValue $value @('to');prefabInstanceOverride=$prefabInstance;opaquePrefabOverride=$opaque;valueTruncated=$truncated;confidence=$confidence;object=$object;owner=$owner})
        }
    }
}
function Impact-Categories($Change){
    if($Change.opaquePrefabOverride){return @()}
    $text=("$($Change.component) $($Change.property) $($Change.label)").ToLowerInvariant();$categories=@()
    if($Change.component -match '(^|\.)Transform$' -or $text -match 'localposition|localrotation|localeuler|localscale'){$categories+='transforms'}
    if($Change.component -match 'Collider' -or $text -match 'collider'){$categories+='colliders'}
    if($text -match 'm_istrigger|\btrigger\b'){$categories+='triggers'}
    if($text -match 'unityevent|persistentcalls'){$categories+='unityEvents'}
    if($text -match 'material'){$categories+='materials'}
    if($Change.component -match 'Audio' -or $text -match 'audioclip|m_clip'){$categories+='audio'}
    if($Change.component -match 'ParticleSystem' -or $text -match 'particle'){$categories+='particleSystems'}
    if($text -match 'm_isactive'){$categories+='activeState'}
    $before=TextValue $Change.before;$after=TextValue $Change.after
    if("$before $after" -match '\{fileID:' -or $text -match 'objectreference|reference'){$categories+='references'}
    return @($categories|Select-Object -Unique)
}
function Emit-Error([string]$Project,[string]$Asset,[string]$CliVersion,[string[]]$Errors,[string[]]$Warnings=@(),[string]$BaselineBlobSha=$null,[string]$CandidateBlobSha=$null){
    $result=[ordered]@{success=$false;projectPath=$Project;assetPath=$Asset;baseline=[ordered]@{kind='commit';ref='HEAD';blobSha=$BaselineBlobSha};candidate=[ordered]@{kind=$Source.ToLowerInvariant();ref=if($Source -eq 'Index'){'index'}else{'working-tree'};blobSha=$CandidateBlobSha};cliVersion=$CliVersion;totalChanges=0;counts=[ordered]@{added=0;removed=0;modified=0};groups=@();opaquePrefabOverrideGroups=0;truncation=[ordered]@{maxGroups=$MaxGroups;maxPropertiesPerGroup=$MaxPropertiesPerGroup;omittedGroups=0;omittedProperties=0;cliValueTruncations=0};warnings=$Warnings;errors=$Errors}
    if($IncludeImpactSummary){$result.impactSummary=[ordered]@{coverage='complete';unclassifiedOpaquePrefabOverrideGroups=0;categories=@()}}
    $result|ConvertTo-Json -Depth 20
}

try{
    if(-not(Test-Path -LiteralPath $contractPath -PathType Leaf)){throw "Unity CLI dependency contract is missing: $contractPath"}
    $contract=Get-Content -Raw -LiteralPath $contractPath|ConvertFrom-Json
    $project=FullPath((Resolve-Path -LiteralPath $UnityProjectRoot).Path)
    foreach($root in @('Assets','Packages','ProjectSettings')){if(-not(Test-Path -LiteralPath (Join-Path $project $root) -PathType Container)){throw "UnityProjectRoot is not an unambiguous Unity project; missing $root at $project"}}
    $candidate=if([IO.Path]::IsPathRooted($AssetPath)){FullPath $AssetPath}else{FullPath(Join-Path $project $AssetPath)}
    $projectPrefix=$project+[IO.Path]::DirectorySeparatorChar
    if(-not($candidate.StartsWith($projectPrefix,[StringComparison]::OrdinalIgnoreCase))){throw "AssetPath must remain inside UnityProjectRoot: $candidate"}
    if(-not(Test-Path -LiteralPath $candidate -PathType Leaf)){throw "AssetPath does not identify a file: $candidate"}
    $extension=[IO.Path]::GetExtension($candidate).ToLowerInvariant()
    if($extension -notin @('.unity','.prefab')){throw "Semantic Unity CLI analysis is unavailable for '$extension' files in v1. Use an explicit .unity or .prefab path; raw git diff is not used automatically."}
    $relative=$candidate.Substring($projectPrefix.Length).Replace('\','/')
    try{$cli=Resolve-Executable $UnityCliPath 'unity.exe' 'Unity CLI is unavailable. Install the pinned version with install-agent-skill.ps1 -InstallUnityCli.'}catch{Emit-Error $project $relative '' @($_.Exception.Message);exit 1}
    try{$versionRun=Invoke-Process $cli @('--version') $project}catch{Emit-Error $project $relative '' @($_.Exception.Message);exit 1}
    $detected=$versionRun.StdOut.Trim()
    if($versionRun.ExitCode -ne 0 -or -not$detected){Emit-Error $project $relative '' @("Could not read Unity CLI version: $($versionRun.StdErr.Trim())");exit 1}
    if($detected -ne [string]$contract.requiredVersion){Emit-Error $project $relative $detected @("Unity Scene Context requires Unity CLI $($contract.requiredVersion); detected $detected. Use -InstallUnityCli to install or replace the required version.");exit 1}
    try{$git=Resolve-Executable $null 'git.exe' 'Git is unavailable; saved Unity VCS analysis requires Git.'}catch{Emit-Error $project $relative $detected @($_.Exception.Message);exit 1}
    try{$repoRoot=FullPath((Invoke-Git $git @('rev-parse','--show-toplevel') $project).StdOut.Trim())}catch{Emit-Error $project $relative $detected @("UnityProjectRoot is not inside a Git worktree. $($_.Exception.Message)");exit 1}
    $repoPrefix=$repoRoot+[IO.Path]::DirectorySeparatorChar
    if(-not($candidate.StartsWith($repoPrefix,[StringComparison]::OrdinalIgnoreCase))){Emit-Error $project $relative $detected @('The selected asset is not inside the Git worktree containing UnityProjectRoot.');exit 1}
    $repoRelative=$candidate.Substring($repoPrefix.Length).Replace('\','/')
    $baselineRun=Invoke-Git $git @('rev-parse','--verify',"HEAD:$repoRelative") $project @{} $null -AllowFailure
    $baselineBlobSha=if($baselineRun.ExitCode -eq 0){$baselineRun.StdOut.Trim()}else{$null}
    $candidateBlobSha=$null;$cliEnvironment=@{};$cliArguments=@('vcs','diff',$relative,'--from','HEAD')
    if($Source -eq 'Index'){
        $temporaryObjectDirectory=Join-Path ([IO.Path]::GetTempPath()) ('unity-scene-context-git-objects-'+[Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $temporaryObjectDirectory|Out-Null
        $commonDirectory=FullPath((Invoke-Git $git @('rev-parse','--path-format=absolute','--git-common-dir') $project).StdOut.Trim());$alternateObjects=Join-Path $commonDirectory 'objects'
        if(-not(Test-Path -LiteralPath $alternateObjects -PathType Container)){throw "Git object database was not found: $alternateObjects"}
        $indexPath=(Invoke-Git $git @('rev-parse','--path-format=absolute','--git-path','index') $project).StdOut.Trim();$temporaryIndex=Join-Path $temporaryObjectDirectory 'index'
        if(-not(Test-Path -LiteralPath $indexPath -PathType Leaf)){throw "Git index was not found: $indexPath"}
        Copy-Item -LiteralPath $indexPath -Destination $temporaryIndex
        $cliEnvironment=@{GIT_INDEX_FILE=$temporaryIndex;GIT_OBJECT_DIRECTORY=$temporaryObjectDirectory;GIT_ALTERNATE_OBJECT_DIRECTORIES=$alternateObjects;GIT_AUTHOR_NAME='Unity Scene Context';GIT_AUTHOR_EMAIL='noreply@unity-scene-context.invalid';GIT_COMMITTER_NAME='Unity Scene Context';GIT_COMMITTER_EMAIL='noreply@unity-scene-context.invalid'}
        $tree=(Invoke-Git $git @('write-tree') $project $cliEnvironment).StdOut.Trim()
        $commit=(Invoke-Git $git @('commit-tree',$tree,'-p','HEAD') $project $cliEnvironment "temporary Unity Scene Context index candidate`n").StdOut.Trim()
        $candidateRun=Invoke-Git $git @('rev-parse','--verify',"$commit`:$repoRelative") $project $cliEnvironment $null -AllowFailure
        if($candidateRun.ExitCode -ne 0){Emit-Error $project $relative $detected @('The selected asset is not present in the staged index candidate.') @() $baselineBlobSha;exit 1}
        $candidateBlobSha=$candidateRun.StdOut.Trim();$cliArguments+=@('--to',$commit)
    }else{
        $candidateRun=Invoke-Git $git @('hash-object',"--path=$repoRelative",$candidate) $project @{} $null -AllowFailure
        if($candidateRun.ExitCode -eq 0){$candidateBlobSha=$candidateRun.StdOut.Trim()}
    }
    $cliArguments+=@('--format','json','--non-interactive')
    try{$run=Invoke-Process $cli $cliArguments $project $cliEnvironment}catch{Emit-Error $project $relative $detected @($_.Exception.Message) @() $baselineBlobSha $candidateBlobSha;exit 1}
    if($run.ExitCode -ne 0){Emit-Error $project $relative $detected @("Unity CLI vcs diff failed with exit code $($run.ExitCode): $($run.StdErr.Trim())") @() $baselineBlobSha $candidateBlobSha;exit 1}
    try{$payload=$run.StdOut|ConvertFrom-Json}catch{Emit-Error $project $relative $detected @("Unity CLI returned malformed JSON: $($_.Exception.Message)") @() $baselineBlobSha $candidateBlobSha;exit 1}
    $warnings=@();$cliWarnings=PropertyValue $payload @('warnings');if($cliWarnings){$warnings+=@($cliWarnings|ForEach-Object{TextValue $_})}
    $data=PropertyValue $payload @('data');if($null -eq $data){$data=$payload}
    if([bool](PropertyValue $data @('valuesTruncated'))){$warnings+='Unity CLI truncated one or more before/after values.'}
    $uncertain=PropertyValue $data @('uncertainMatches');if($uncertain -and [int]$uncertain -gt 0){$warnings+="Unity CLI reported $uncertain uncertain object matches."}
    $cliErrors=PropertyValue $payload @('errors');if($cliErrors){Emit-Error $project $relative $detected @($cliErrors|ForEach-Object{TextValue $_}) $warnings $baselineBlobSha $candidateBlobSha;exit 1}
    $changes=New-Object 'Collections.Generic.List[object]';Collect-CliChanges $data $changes
    $normalized=@($changes|Where-Object{-not(Equivalent $_.property $_.before $_.after $NumericTolerance)})
    $opaqueCount=@($normalized|Where-Object opaquePrefabOverride).Count
    if($opaqueCount -gt 0){$warnings+="$opaqueCount PrefabInstance m_Modification record(s) are opaque because Unity CLI $detected reports them as truncated aggregates; property-level details were not inferred."}
    foreach($change in $normalized){$anchor=if($change.object){$change.object.anchor}else{$null};$change|Add-Member -NotePropertyName groupKey -NotePropertyValue "$($change.objectPath)`u{001f}$($change.component)`u{001f}$anchor"}
    $allGroups=@($normalized|Group-Object groupKey|Sort-Object Name);$returnedGroups=@();$omittedProperties=0
    foreach($group in @($allGroups|Select-Object -First $MaxGroups)){
        $items=@($group.Group|Group-Object property,kind|ForEach-Object{$first=$_.Group[0];[pscustomobject]@{property=$first.property;label=$first.label;kind=$first.kind;before=TextValue($first.before);after=TextValue($first.after);prefabInstanceOverride=[bool](@($_.Group|Where-Object prefabInstanceOverride).Count);opaquePrefabOverride=[bool](@($_.Group|Where-Object opaquePrefabOverride).Count);valueTruncated=[bool](@($_.Group|Where-Object valueTruncated).Count);occurrences=$_.Count}}|Sort-Object property,kind)
        $returned=@($items|Select-Object -First $MaxPropertiesPerGroup);$omitted=[Math]::Max(0,$items.Count-$returned.Count);$omittedProperties+=$omitted
        $first=$group.Group[0];$returnedGroups+=[pscustomobject]@{objectPath=$first.objectPath;component=$first.component;changeCount=$group.Count;confidence=$first.confidence;object=$first.object;owner=$first.owner;prefabInstanceOverride=[bool](@($group.Group|Where-Object prefabInstanceOverride).Count);opaquePrefabOverride=[bool](@($group.Group|Where-Object opaquePrefabOverride).Count);properties=$returned;omittedProperties=$omitted}
    }
    $omittedGroups=[Math]::Max(0,$allGroups.Count-$returnedGroups.Count)
    if($omittedGroups){$omittedProperties+=@($allGroups|Select-Object -Skip $MaxGroups|ForEach-Object{@($_.Group|Group-Object property,kind).Count}|Measure-Object -Sum).Sum}
    $result=[ordered]@{success=$true;projectPath=$project;assetPath=$relative;baseline=[ordered]@{kind='commit';ref='HEAD';blobSha=$baselineBlobSha};candidate=[ordered]@{kind=$Source.ToLowerInvariant();ref=if($Source -eq 'Index'){'index'}else{'working-tree'};blobSha=$candidateBlobSha};cliVersion=$detected;totalChanges=$normalized.Count;counts=[ordered]@{added=@($normalized|Where-Object kind -eq added).Count;removed=@($normalized|Where-Object kind -eq removed).Count;modified=@($normalized|Where-Object kind -eq modified).Count};groups=$returnedGroups;opaquePrefabOverrideGroups=$opaqueCount;truncation=[ordered]@{maxGroups=$MaxGroups;maxPropertiesPerGroup=$MaxPropertiesPerGroup;omittedGroups=$omittedGroups;omittedProperties=[int]$omittedProperties;cliValueTruncations=@($normalized|Where-Object valueTruncated).Count};warnings=$warnings;errors=@()}
    if($IncludeImpactSummary){
        $categoryCounts=[ordered]@{};foreach($change in $normalized){foreach($category in @(Impact-Categories $change)){if(-not$categoryCounts.Contains($category)){$categoryCounts[$category]=0};$categoryCounts[$category]++}}
        $categories=@($categoryCounts.GetEnumerator()|Sort-Object Name|ForEach-Object{[pscustomobject]@{category=$_.Key;changeCount=$_.Value}})
        $result.impactSummary=[ordered]@{coverage=if($opaqueCount -gt 0 -or @($normalized|Where-Object valueTruncated).Count -gt 0){'partial'}else{'complete'};unclassifiedOpaquePrefabOverrideGroups=$opaqueCount;categories=$categories}
    }
    $result|ConvertTo-Json -Depth 20
}catch{
    if($project -and $relative){Emit-Error $project $relative $detected @($_.Exception.Message) @() $baselineBlobSha $candidateBlobSha;exit 1}
    throw
}finally{
    if($temporaryObjectDirectory){
        $resolvedTemp=FullPath([IO.Path]::GetTempPath());$resolvedObjects=FullPath($temporaryObjectDirectory)
        if($resolvedObjects.StartsWith($resolvedTemp+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $resolvedObjects)){Remove-Item -LiteralPath $resolvedObjects -Recurse -Force -ErrorAction SilentlyContinue}
    }
}
