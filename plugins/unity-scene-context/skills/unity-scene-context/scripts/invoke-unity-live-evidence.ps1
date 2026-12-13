#requires -Version 7.6
#requires -PSEdition Core
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$UnityProjectRoot,
    [Parameter(Mandatory)][ValidatePattern('^Assets/.+\.(unity|prefab)$')][string]$AssetPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ObjectName,
    [Parameter(Mandatory)][ValidateSet('Callback','PrefabSource','Transform')][string]$View,
    [switch]$LocalFileIds,
    [string]$StatusToken,
    [string]$UnityCliPath
)
$ErrorActionPreference='Stop'
if ($LocalFileIds -and $View -ne 'Callback') { throw '-LocalFileIds applies to the Callback view.' }

function Get-ContainerLocalFileId([string]$GlobalId,[string]$ContainerGuid) {
    # A prefab instance's object ID belongs to its source, even when the asset GUID names this container.
    if ($GlobalId -match '^GlobalObjectId_V1-[123]-([a-f0-9]{32})-([0-9]+)-0$' -and $Matches[1] -ieq $ContainerGuid) {
        $unsigned=0UL
        if ([UInt64]::TryParse($Matches[2],[ref]$unsigned) -and $unsigned) {
            return [BitConverter]::ToInt64([BitConverter]::GetBytes($unsigned)).ToString([Globalization.CultureInfo]::InvariantCulture)
        }
    }
}

$helper=Join-Path $PSScriptRoot 'invoke-agent-context.ps1'
$arguments=@{UnityProjectRoot=$UnityProjectRoot}
if ($UnityCliPath) { $arguments.UnityCliPath=$UnityCliPath }
$query=@{objectName=$ObjectName;include=@('hierarchy')}
if ($View -eq 'Callback') { $query.include=@('events:summary') }
if ($View -eq 'Transform') { $query.include=@('transform') }
$operation='objectDetails'
if ($AssetPath.EndsWith('.prefab',[StringComparison]::OrdinalIgnoreCase)) {
    $operation='prefabDetails'
    $query.assetPath=$AssetPath
} else { $query.scenePath=$AssetPath }

$response=& $helper @arguments -Operation $operation -QueryJson ($query | ConvertTo-Json -Compress) -StatusToken $StatusToken
if (-not $response.success -or -not $response.runtimeFresh -or $response.outputPaths.Count -ne 1) {
    throw "Live $operation did not return one fresh object result. $($response.errorCategory)"
}
$object=Get-Content -LiteralPath $response.outputPaths[0] -Raw | ConvertFrom-Json -AsHashtable
$lookupPath=if ($View -eq 'PrefabSource') { $object.prefabSourcePath } elseif ($LocalFileIds) { $object.containerPath }
$asset=$null
if ($lookupPath) {
    $query=@{assetPath=$lookupPath;include=@('hierarchy')} | ConvertTo-Json -Compress
    $assetResponse=& $helper @arguments -Operation assetDetails -QueryJson $query -StatusToken $response.statusToken
    if (-not $assetResponse.success -or -not $assetResponse.runtimeFresh -or $assetResponse.outputPaths.Count -ne 1 -or
        $assetResponse.editorSessionId -cne $response.editorSessionId) {
        throw "Live assetDetails did not return one fresh asset result. $($assetResponse.errorCategory)"
    }
    $asset=Get-Content -LiteralPath $assetResponse.outputPaths[0] -Raw | ConvertFrom-Json -AsHashtable
    if ($asset.assetPath -cne $lookupPath -or $asset.guid -notmatch '^[0-9a-f]{32}$') {
        throw 'The Editor returned an unexpected asset path or GUID.'
    }
}
$evidence=[ordered]@{
    source='liveEditor'
    provenance=$response.provenance
    assetPath=$object.containerPath
    objectName=$object.name
    indexedPath=$object.indexedPath
    partial=[bool]($response.counts.hasMore -or $response.partialProjections.Count -or $response.projectionWarnings.Count)
}
if ($View -eq 'Callback') {
    if ($LocalFileIds) { $evidence.containerGuid=$asset.guid }
    $evidence.callbacks=@(foreach ($component in $object.components) {
        foreach ($listener in $component.eventSummary) {
            $callback=[ordered]@{
                eventPath=$listener.eventPath
                listenerIndex=$listener.listenerIndex
                componentType=$listener.componentType
                componentGlobalObjectId=$component.componentGlobalObjectId
                targetName=$listener.targetName
                targetType=$listener.targetType
                targetIndexedPath=$listener.targetIndexedPath
                targetComponentOrdinal=$listener.targetComponentOrdinal
                targetGlobalObjectId=$listener.targetGlobalObjectId
                targetAssetPath=$listener.targetAssetPath
                targetScriptPath=$listener.targetScriptPath
                targetPathAmbiguous=$listener.targetPathAmbiguous
                method=$listener.method
                mode=$listener.mode
                argument=$listener.argument
            }
            if ($LocalFileIds) {
                $callback.componentLocalFileId=Get-ContainerLocalFileId $component.componentGlobalObjectId $asset.guid
                $callback.targetLocalFileId=if (-not $listener.targetPathAmbiguous) { Get-ContainerLocalFileId $listener.targetGlobalObjectId $asset.guid }
            }
            $callback
        }
    })
} elseif ($View -eq 'Transform') {
    $projections=@(foreach ($component in $object.components) {
        if ($component.projection.kind -cin 'transform','rectTransform') { $component.projection }
    })
    if ($projections.Count -ne 1) { throw 'Expected one live Transform projection.' }
    $evidence.transformDisplay=$projections[0].values
} else {
    $evidence.prefabSource=if ($asset) { [ordered]@{assetPath=$asset.assetPath;guid=$asset.guid;provenance=$assetResponse.provenance} }
}
$evidence | ConvertTo-Json -Depth 8 -Compress
