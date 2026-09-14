<#
.SYNOPSIS
Returns a bounded semantic summary of one saved Unity scene or prefab working-tree diff.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$UnityProjectRoot,
    [Parameter(Mandatory=$true)][string]$AssetPath,
    [ValidateRange(1,500)][int]$MaxGroups=50,
    [ValidateRange(1,500)][int]$MaxPropertiesPerGroup=20,
    [ValidateRange(0.000000001,1.0)][double]$NumericTolerance=0.00001,
    [string]$UnityCliPath
)

$ErrorActionPreference='Stop'
$contractPath=Join-Path $PSScriptRoot '..\references\unity-cli-dependency.json'

function FullPath([string]$Path){[IO.Path]::GetFullPath($Path).TrimEnd('\','/')}
function PropertyValue($Object,[string[]]$Names){
    if($null -eq $Object){return $null}
    foreach($name in $Names){$property=$Object.PSObject.Properties[$name];if($null -ne $property){return $property.Value}}
    return $null
}
function TextValue($Value){
    if($null -eq $Value){return ''}
    if($Value -is [string]){return $Value}
    if($Value -is [bool]){return $Value.ToString().ToLowerInvariant()}
    if($Value -is [ValueType]){return [Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture)}
    return ($Value|ConvertTo-Json -Depth 20 -Compress)
}
function Resolve-Cli([string]$Explicit){
    if($Explicit){
        if(-not(Test-Path -LiteralPath $Explicit -PathType Leaf)){throw "UnityCliPath does not identify a file: $Explicit"}
        return FullPath((Resolve-Path -LiteralPath $Explicit).Path)
    }
    $commands=@(Get-Command unity.exe -CommandType Application -All -ErrorAction SilentlyContinue|Select-Object -ExpandProperty Source -Unique)
    if($commands.Count -eq 0){throw 'Unity CLI is unavailable. Install the pinned version with install-agent-skill.ps1 -InstallUnityCli.'}
    if($commands.Count -gt 1){throw "More than one unity.exe is on PATH. Pass -UnityCliPath explicitly. Candidates: $($commands -join ', ')"}
    return FullPath($commands[0])
}
function Invoke-Cli([string]$File,[string[]]$Arguments,[string]$WorkingDirectory){
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$File;$start.WorkingDirectory=$WorkingDirectory;$start.UseShellExecute=$false
    $start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true;$start.CreateNoWindow=$true
    $start.Arguments=($Arguments|ForEach-Object{'"'+($_ -replace '(\\*)"','$1$1\"' -replace '(\\+)$','$1$1')+'"'}) -join ' '
    $process=New-Object Diagnostics.Process;$process.StartInfo=$start
    try{if(-not$process.Start()){throw 'The process did not start.'}}catch{throw "Could not execute Unity CLI at $File. Check access permissions and executable conflicts. $($_.Exception.Message)"}
    $stdout=$process.StandardOutput.ReadToEnd();$stderr=$process.StandardError.ReadToEnd();$process.WaitForExit()
    [pscustomobject]@{ExitCode=$process.ExitCode;StdOut=$stdout;StdErr=$stderr}
}
function Numbers([string]$Text){
    $matches=[regex]::Matches($Text,'[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?')
    @($matches|ForEach-Object{[double]::Parse($_.Value,[Globalization.CultureInfo]::InvariantCulture)})
}
function Equivalent([string]$Property,[string]$Left,[string]$Right,[double]$Tolerance){
    if([string]::Equals($Left,$Right,[StringComparison]::Ordinal)){return $true}
    $a=Numbers $Left;$b=Numbers $Right
    if($a.Count -eq 0 -or $a.Count -ne $b.Count){return $false}
    $lower=$Property.ToLowerInvariant()
    if($a.Count -eq 4 -and ($lower.Contains('rotation') -or $lower.Contains('quaternion'))){
        $direct=$true;$negated=$true
        for($i=0;$i -lt 4;$i++){$direct=$direct -and ([Math]::Abs($a[$i]-$b[$i]) -le $Tolerance);$negated=$negated -and ([Math]::Abs($a[$i]+$b[$i]) -le $Tolerance)}
        if($direct -or $negated){return $true}
    }
    if($a.Count -eq 3 -and ($lower.Contains('euler') -or $lower.Contains('rotation'))){
        for($i=0;$i -lt 3;$i++){$delta=[Math]::Abs((($a[$i]-$b[$i]+180)%360+360)%360-180);if($delta -gt $Tolerance){return $false}}
        return $true
    }
    for($i=0;$i -lt $a.Count;$i++){if([Math]::Abs($a[$i]-$b[$i]) -gt $Tolerance){return $false}}
    return $true
}
function Collect-Changes($Node,[Collections.Generic.List[object]]$Output,[string]$ObjectPath='',[string]$Component='',[string]$InheritedKind='',[bool]$InheritedOverride=$false){
    if($null -eq $Node){return}
    if($Node -is [Collections.IEnumerable] -and $Node -isnot [string] -and $Node -isnot [Management.Automation.PSCustomObject]){foreach($item in $Node){Collect-Changes $item $Output $ObjectPath $Component $InheritedKind $InheritedOverride};return}
    if($Node -isnot [Management.Automation.PSCustomObject]){return}
    $nextObject=TextValue(PropertyValue $Node @('objectPath','hierarchyPath','gameObjectPath','object','gameObject'))
    if(-not$nextObject){$nextObject=$ObjectPath}
    $nextComponent=TextValue(PropertyValue $Node @('componentType','component','componentName'))
    $semanticObject=PropertyValue $Node @('object');if(-not$nextComponent -and $semanticObject){$nextComponent=TextValue(PropertyValue $semanticObject @('class','type','name'))}
    if(-not$nextComponent){$nextComponent=$Component}
    $kind=TextValue(PropertyValue $Node @('change','changeType','changeKind','status','operation','kind'));if(-not$kind){$kind=$InheritedKind}
    $property=TextValue(PropertyValue $Node @('propertyPath','fieldPath','property','field'))
    $before=PropertyValue $Node @('from','before','oldValue','beforeValue','left','originalValue')
    $after=PropertyValue $Node @('to','after','newValue','afterValue','right','currentValue','value')
    $overrideValue=PropertyValue $Node @('prefabInstance','prefabInstanceOverride','isPrefabOverride','prefabOverride');$isOverride=$InheritedOverride -or [bool]$overrideValue
    $children=PropertyValue $Node @('values','changes','changedFields')
    if($property -or ($kind -and ($null -ne $before -or $null -ne $after)) -or ($kind -and $null -eq $children)){
        $normalizedKind=if($kind -match 'add|create'){ 'added' }elseif($kind -match 'remove|delete'){ 'removed' }else{'modified'}
        $Output.Add([pscustomobject]@{objectPath=if($nextObject){$nextObject}else{'<asset>'};component=if($nextComponent){$nextComponent}else{'<object>'};property=if($property){$property}else{'<object>'};kind=$normalizedKind;before=TextValue($before);after=TextValue($after);prefabInstanceOverride=$isOverride})
        return
    }
    foreach($propertyInfo in $Node.PSObject.Properties){Collect-Changes $propertyInfo.Value $Output $nextObject $nextComponent $kind $isOverride}
}
function Emit-Error([string]$Project,[string]$Asset,[string]$CliVersion,[string[]]$Errors,[string[]]$Warnings=@()){
    [ordered]@{success=$false;projectPath=$Project;assetPath=$Asset;baseline='HEAD';cliVersion=$CliVersion;totalChanges=0;counts=[ordered]@{added=0;removed=0;modified=0};groups=@();truncation=[ordered]@{maxGroups=$MaxGroups;maxPropertiesPerGroup=$MaxPropertiesPerGroup;omittedGroups=0;omittedProperties=0};warnings=$Warnings;errors=$Errors}|ConvertTo-Json -Depth 20
}

if(-not(Test-Path -LiteralPath $contractPath -PathType Leaf)){throw "Unity CLI dependency contract is missing: $contractPath"}
$contract=Get-Content -Raw -LiteralPath $contractPath|ConvertFrom-Json
$project=FullPath((Resolve-Path -LiteralPath $UnityProjectRoot).Path)
$roots=@('Assets','Packages','ProjectSettings');foreach($root in $roots){if(-not(Test-Path -LiteralPath (Join-Path $project $root) -PathType Container)){throw "UnityProjectRoot is not an unambiguous Unity project; missing $root at $project"}}
$candidate=if([IO.Path]::IsPathRooted($AssetPath)){FullPath $AssetPath}else{FullPath(Join-Path $project $AssetPath)}
$projectPrefix=$project+[IO.Path]::DirectorySeparatorChar
if(-not($candidate.StartsWith($projectPrefix,[StringComparison]::OrdinalIgnoreCase))){throw "AssetPath must remain inside UnityProjectRoot: $candidate"}
if(-not(Test-Path -LiteralPath $candidate -PathType Leaf)){throw "AssetPath does not identify a file: $candidate"}
$extension=[IO.Path]::GetExtension($candidate).ToLowerInvariant()
if($extension -notin @('.unity','.prefab')){throw "Semantic Unity CLI analysis is unavailable for '$extension' files in v1. Use an explicit .unity or .prefab path; raw git diff is not used automatically."}
$relative=$candidate.Substring($projectPrefix.Length).Replace('\','/')
try{$cli=Resolve-Cli $UnityCliPath}catch{Emit-Error $project $relative '' @($_.Exception.Message);exit 1}
try{$versionRun=Invoke-Cli $cli @('--version') $project}catch{Emit-Error $project $relative '' @($_.Exception.Message);exit 1}
$detected=$versionRun.StdOut.Trim()
if($versionRun.ExitCode -ne 0 -or -not$detected){Emit-Error $project $relative '' @("Could not read Unity CLI version: $($versionRun.StdErr.Trim())");exit 1}
if($detected -ne [string]$contract.requiredVersion){Emit-Error $project $relative $detected @("Unity Scene Context requires Unity CLI $($contract.requiredVersion); detected $detected. Use -InstallUnityCli to install or replace the required version.");exit 1}
try{$run=Invoke-Cli $cli @('vcs','diff',$relative,'--from','HEAD','--format','json','--non-interactive') $project}catch{Emit-Error $project $relative $detected @($_.Exception.Message);exit 1}
if($run.ExitCode -ne 0){Emit-Error $project $relative $detected @("Unity CLI vcs diff failed with exit code $($run.ExitCode): $($run.StdErr.Trim())");exit 1}
try{$payload=$run.StdOut|ConvertFrom-Json}catch{Emit-Error $project $relative $detected @("Unity CLI returned malformed JSON: $($_.Exception.Message)");exit 1}
$warnings=@();$cliWarnings=PropertyValue $payload @('warnings');if($cliWarnings){$warnings+=@($cliWarnings|ForEach-Object{TextValue $_})}
$dataWarnings=PropertyValue $payload @('data');if($dataWarnings -and [bool](PropertyValue $dataWarnings @('valuesTruncated'))){$warnings+='Unity CLI truncated one or more before/after values.'};$uncertain=PropertyValue $dataWarnings @('uncertainMatches');if($uncertain -and [int]$uncertain -gt 0){$warnings+="Unity CLI reported $uncertain uncertain object matches."}
$cliErrors=PropertyValue $payload @('errors');if($cliErrors){$formatted=@($cliErrors|ForEach-Object{TextValue $_});Emit-Error $project $relative $detected $formatted $warnings;exit 1}
$changes=New-Object 'Collections.Generic.List[object]';$data=PropertyValue $payload @('data');if($null -eq $data){$data=$payload};Collect-Changes $data $changes
$normalized=@($changes|Where-Object{-not(Equivalent $_.property $_.before $_.after $NumericTolerance)})
$allGroups=@($normalized|Group-Object objectPath,component|Sort-Object Name)
$returnedGroups=@();$omittedProperties=0
foreach($group in @($allGroups|Select-Object -First $MaxGroups)){
    $items=@($group.Group|Group-Object property,kind|ForEach-Object{$first=$_.Group[0];[pscustomobject]@{property=$first.property;kind=$first.kind;before=$first.before;after=$first.after;prefabInstanceOverride=[bool](@($_.Group|Where-Object prefabInstanceOverride).Count);occurrences=$_.Count}}|Sort-Object property,kind)
    $returned=@($items|Select-Object -First $MaxPropertiesPerGroup);$omitted=[Math]::Max(0,$items.Count-$returned.Count);$omittedProperties+=$omitted
    $first=$group.Group[0];$returnedGroups+=[pscustomobject]@{objectPath=$first.objectPath;component=$first.component;changeCount=$group.Count;prefabInstanceOverride=[bool](@($group.Group|Where-Object prefabInstanceOverride).Count);properties=$returned;omittedProperties=$omitted}
}
$omittedGroups=[Math]::Max(0,$allGroups.Count-$returnedGroups.Count)
if($omittedGroups){$omittedProperties+=@($allGroups|Select-Object -Skip $MaxGroups|ForEach-Object{@($_.Group|Group-Object property,kind).Count}|Measure-Object -Sum).Sum}
[ordered]@{success=$true;projectPath=$project;assetPath=$relative;baseline='HEAD';cliVersion=$detected;totalChanges=$normalized.Count;counts=[ordered]@{added=@($normalized|Where-Object kind -eq added).Count;removed=@($normalized|Where-Object kind -eq removed).Count;modified=@($normalized|Where-Object kind -eq modified).Count};groups=$returnedGroups;truncation=[ordered]@{maxGroups=$MaxGroups;maxPropertiesPerGroup=$MaxPropertiesPerGroup;omittedGroups=$omittedGroups;omittedProperties=[int]$omittedProperties};warnings=$warnings;errors=@()}|ConvertTo-Json -Depth 20
