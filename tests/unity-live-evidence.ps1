#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('usc-live-evidence-tests-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $helper=Join-Path $fixture 'invoke-unity-live-evidence.ps1'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-unity-live-evidence.ps1') -Destination $helper
    [IO.File]::WriteAllText((Join-Path $fixture 'invoke-agent-context.ps1'),@'
param($UnityProjectRoot,$Operation,$QueryJson,$StatusToken)
$query=$QueryJson | ConvertFrom-Json
$guid='0123456789abcdef0123456789abcdef'
if ($Operation -eq 'prefabDetails') {
    if ($StatusToken -cne 'existing-token') { throw 'Initial status token was not forwarded.' }
    $data=@{containerPath=$query.assetPath;name=$query.objectName;components=@(
        @{componentGlobalObjectId="GlobalObjectId_V1-2-$guid-18446744073709551615-0";eventSummary=@(
            @{targetGlobalObjectId="GlobalObjectId_V1-2-$guid-5-0";targetScriptPath='Assets/Receiver.cs'},
            @{targetGlobalObjectId='GlobalObjectId_V1-3-ffffffffffffffffffffffffffffffff-5-0'},
            @{targetGlobalObjectId="GlobalObjectId_V1-2-$guid-5-0";targetPathAmbiguous=$true}
        )},
        @{componentGlobalObjectId="GlobalObjectId_V1-2-$guid-5-19";eventSummary=@(@{})}
    )}
} elseif ($Operation -eq 'objectDetails') {
    if ($query.include[0] -cne 'transform') { throw 'Expected transform projection' }
    $kind=if ($query.objectName -ceq 'Button') { 'rectTransform' } else { 'transform' }
    $data=@{containerPath=$query.scenePath;name=$query.objectName;components=@(
        @{projection=@{kind=$kind;values=@(@{name='localPosition';value='(1.00, 2.00, 3.00)'})}}
    )}
} elseif ($Operation -eq 'assetDetails') {
    if ($StatusToken -cne 'fresh-token') { throw 'Asset lookup did not reuse the fresh status token.' }
    $data=@{assetPath=$query.assetPath;guid=$guid}
} else { throw "Unexpected fixture operation $Operation" }
$path=Join-Path $PSScriptRoot "$Operation.json"
[IO.File]::WriteAllText($path,($data | ConvertTo-Json -Depth 10))
[pscustomobject]@{success=$true;runtimeFresh=$true;outputPaths=@($path);editorSessionId='same-session';statusToken='fresh-token';provenance='live'}
'@)
    $result=& $helper -UnityProjectRoot $fixture -AssetPath 'Assets/Menu.prefab' -ObjectName 'Button' -View Callback -LocalFileIds -StatusToken 'existing-token' | ConvertFrom-Json
    if ($result.callbacks.Count -ne 4 -or $result.callbacks[0].targetScriptPath -cne 'Assets/Receiver.cs' -or $result.callbacks[0].componentLocalFileId -cne '-1' -or
        $result.callbacks[0].targetLocalFileId -cne '5' -or $null -ne $result.callbacks[1].targetScriptPath -or $null -ne $result.callbacks[1].targetLocalFileId -or
        $null -ne $result.callbacks[2].targetLocalFileId -or $null -ne $result.callbacks[3].componentLocalFileId) {
        throw 'Expected signed local IDs and null IDs for external, ambiguous, and instantiated references.'
    }
    foreach ($name in 'Lamp','Button') {
        $live=& $helper -UnityProjectRoot $fixture -AssetPath 'Assets/Stage.unity' -ObjectName $name -View Transform | ConvertFrom-Json
        if ($live.transformDisplay[0].value -cne '(1.00, 2.00, 3.00)' -or $live.source -cne 'liveEditor') {
            throw "Expected local display coordinates with live provenance for $name"
        }
    }
    'Live evidence fileID, Transform and status-token checks passed.'
} finally {
    Get-ChildItem -LiteralPath $fixture -File | Remove-Item
    Remove-Item -LiteralPath $fixture
}
