#requires -Version 7.6
#requires -PSEdition Core
$ErrorActionPreference = 'Stop'
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('unity-callback-arguments-' + [guid]::NewGuid().ToString('N'))
$helper = Join-Path $PSScriptRoot '../plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-unity-asset-context.ps1'
try {
    foreach ($directory in @('Assets', 'Packages', 'ProjectSettings')) {
        [void][IO.Directory]::CreateDirectory((Join-Path $fixture $directory))
    }
    $scene = @'
--- !u!1 &10
GameObject:
  m_Name: Button
--- !u!114 &20
MonoBehaviour:
  m_GameObject: {fileID: 10}
  onClick:
    m_PersistentCalls:
      m_Calls:
      - m_Target: {fileID: 0}
        m_MethodName: Dynamic
        m_Mode: 0
        m_CallState: 2
      - m_Target: {fileID: 0}
        m_MethodName: Object
        m_Mode: 2
        m_CallState: 2
        m_Arguments:
          m_ObjectArgument: {fileID: 5, guid: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa, type: 3}
          m_ObjectArgumentAssemblyTypeName: UnityEngine.Object, UnityEngine
      - m_Target: {fileID: 0}
        m_MethodName: Integer
        m_Mode: 3
        m_CallState: 2
        m_Arguments:
          m_IntArgument: -03
      - m_Target: {fileID: 0}
        m_MethodName: Float
        m_Mode: 4
        m_CallState: 2
        m_Arguments:
          m_FloatArgument: -0.00
      - m_Target: {fileID: 0}
        m_MethodName: String
        m_Mode: 5
        m_CallState: 2
        m_Arguments:
          m_StringArgument: 'hello world'
      - m_Target: {fileID: 0}
        m_MethodName: Boolean
        m_Mode: 6
        m_CallState: 2
        m_Arguments:
          m_BoolArgument: 1
      - m_Target: {fileID: 0}
        m_MethodName: Missing
        m_Mode: 6
        m_CallState: 2
      - m_Target: {fileID: 0}
        m_MethodName: NullString
        m_Mode: 5
        m_CallState: 2
        m_Arguments:
          m_StringArgument:
      - m_Target: {fileID: 0}
        m_MethodName: Invalid
        m_Mode: 6
        m_CallState: 2
        m_Arguments:
          m_BoolArgument: [0, 1]
'@
    [IO.File]::WriteAllText((Join-Path $fixture 'Assets/Callbacks.unity'), $scene)
    [IO.File]::WriteAllText((Join-Path $fixture 'Assets/Argument.asset'), 'argument fixture')
    [IO.File]::WriteAllText((Join-Path $fixture 'Assets/Argument.asset.meta'), "guid: $('a' * 32)`n")
    $result = & $helper -UnityProjectRoot $fixture -AssetPath 'Assets/Callbacks.unity' -QueryJson '{"callback":{"ownerName":"Button"}}' -MaxOutputBytes 16384 | ConvertFrom-Json
    if (-not $result.success -or $result.coverage -cne 'complete' -or $result.totalMatches -ne 9) { throw 'Callback inventory was incomplete.' }
    $m = $result.matches
    if ($null -ne $m[0].argument -or $m[1].argument.kind -cne 'object' -or $m[1].argument.value.guid -cne ('a' * 32) -or
        $m[1].argument.value.resolution -cne 'external' -or $m[1].argument.declaredType -cne 'UnityEngine.Object, UnityEngine' -or
        $m[2].argument.value -cne '-03' -or $m[3].argument.value -cne '-0.00' -or
        $m[4].argument.value -cne 'hello world' -or $m[4].argument.spelling -cne "'hello world'" -or
        $m[5].argument.kind -cne 'bool' -or $m[5].argument.value -cne '1' -or
        $m[6].argument.state -cne 'missing' -or $m[7].argument.state -cne 'null' -or
        $m[8].argument.state -cne 'unsupported') { throw 'Static callback arguments were not preserved accurately.' }
    $resolved = & $helper -UnityProjectRoot $fixture -AssetPath 'Assets/Callbacks.unity' -QueryJson '{"callback":{"ownerName":"Button","method":"Object"}}' -ResolveReferences | ConvertFrom-Json
    if (-not $resolved.success -or @($resolved.referenceTargets).Count -ne 1 -or $resolved.referenceTargets[0].path -cne 'Assets/Argument.asset') {
        throw 'Static object arguments did not resolve against the selected snapshot.'
    }
    $small = & $helper -UnityProjectRoot $fixture -AssetPath 'Assets/Callbacks.unity' -QueryJson '{"callback":{"ownerName":"Button"}}' -MaxOutputBytes 2048 | ConvertFrom-Json
    if (-not $small.success -or $small.coverage -cne 'partial' -or $small.omissions.matches -le 0) { throw 'Output budget did not report omitted listeners.' }
    'Focused callback static argument checks passed.'
} finally {
    if (Test-Path -LiteralPath $fixture) {
        $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
        $resolved = [IO.Path]::GetFullPath($fixture)
        if (-not $resolved.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture escaped the temporary directory.' }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
