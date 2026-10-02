# Query examples

Fresh capability/status barrier:

```json
{"schemaVersion":"3.0","requestId":"status-01","operation":"editorStatus","query":{},"limits":{}}
```

Compact object details (defaults to hierarchy, transform, and components):

```json
{"schemaVersion":"3.0","requestId":"object-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"limits":{"maxSerializedNodes":1200}}
```

Explicit Inspector/reference projections:

```json
{"schemaVersion":"3.0","requestId":"inspector-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","indexedPath":"0/2","include":["hierarchy","components","serializedFields","references:summary","events:summary"],"fieldPaths":["m_SomeComponent.settings"]},"limits":{"maxSerializedNodes":2000,"maxArrayElements":24}}
```

Batch several targets with one Unity request:

```json
{"schemaVersion":"3.0","requestId":"batch-01","operation":"batchObjectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","include":["hierarchy","components","references:summary","events:summary"],"targets":[{"indexedPath":"0/1"},{"indexedPath":"0/2"},{"globalObjectId":"GlobalObjectId_V1-..."}]},"limits":{"maxSerializedNodes":1200,"maxArrayElements":12}}
```

Compact scene wiring summary:

```json
{"schemaVersion":"3.0","requestId":"wiring-01","operation":"sceneWiringSummary","query":{"scenePath":"Assets/Game/Scenes/Main.unity","componentTypes":["Game.FinalWeldManager","Game.WeldingShieldGate","Game.WeldPath","Game.WeldMarkSpot","Game.FinalWeldAudioTrigger","Game.WeldTipMotionTracker"],"include":["identity","activeState","keyReferences","eventSummary"]},"limits":{"maxResults":200}}
```

Each `eventSummary` item is one compact source-to-target wiring edge. The enclosing object supplies the source hierarchy identity; the item supplies source component/event/listener index and target hierarchy/indexed path, component type/ordinal, method, mode, and meaningful static argument.

Deterministic scene-to-prefab comparison with tolerance and truncation:

```json
{"schemaVersion":"3.0","requestId":"compare-01","operation":"compareObjects","query":{"compareScope":"subtree","absoluteTolerance":0.00001,"relativeTolerance":0.00001,"include":["hierarchy","transform","components","physics","references"],"left":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"right":{"assetPath":"Assets/Game/Prefabs/Lamp.prefab","indexedPath":"0/2"}},"limits":{"maxHierarchyDepth":8,"maxResults":500}}
```

Focused UnityEvent comparison between corresponding objects in two saved scenes:

```json
{"schemaVersion":"3.0","requestId":"compare-events-01","operation":"compareObjects","query":{"compareScope":"target","include":["components","events:summary"],"left":{"scenePath":"Assets/Game/Scenes/Test.unity","indexedPath":"0/2"},"right":{"scenePath":"Assets/Game/Scenes/Main.unity","indexedPath":"0/2"}},"limits":{"maxResults":100,"maxSerializedNodes":500}}
```

Comparison results contain one concise difference per listener. Equivalent scene-local targets match by hierarchy path plus component type/ordinal rather than scene-specific global IDs.

Assignable descendant/interface search (inactive objects and disabled components are included; missing scripts are reported separately):

```json
{"schemaVersion":"3.0","requestId":"components-01","operation":"descendantComponents","query":{"scenePath":"Assets/Game/Scenes/Main.unity","rootIndexedPath":"0/1","componentTypes":["UnityEngine.Collider","Game.IInteractable"],"componentScope":"rootAndDescendants","componentMatchMode":"assignable"},"limits":{"maxResults":500,"maxHierarchyDepth":16}}
```

Custom adapter projection (only when advertised by `editorStatus`):

```json
{"schemaVersion":"3.0","requestId":"xri-01","operation":"objectDetails","query":{"assetPath":"Assets/Game/Prefabs/Grab.prefab","indexedPath":"0","include":["hierarchy","components","xri.interactable"]},"limits":{}}
```

Explicit dry-run prune with locked defaults:

```json
{"schemaVersion":"3.0","requestId":"prune-preview-01","operation":"maintainArtifacts","query":{},"limits":{},"maintenance":{"prune":true,"dryRun":true,"retentionDays":30,"maxRequestGroups":200}}
```

PowerShell helper:

```powershell
$skillDirectory = '<skill-directory>'
$unityProjectRoot = '<unity-project-root>'
$queryPath = (New-TemporaryFile).FullName
try {
    @'
{"scenePath":"Assets/Game/Scenes/Main.unity","objectName":"XR - ALUMAPRO","componentTypes":["UnityEngine.Collider"]}
'@ | Set-Content -LiteralPath $queryPath -Encoding UTF8

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context.ps1" `
        -Operation editorStatus -UnityProjectRoot $unityProjectRoot
    # Copy statusToken from that result; it is valid for 30 seconds by default.
    $statusToken = '<statusToken-from-editorStatus-result>'
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context.ps1" `
        -Operation findObjects -UnityProjectRoot $unityProjectRoot -QueryJsonPath $queryPath -StatusToken $statusToken -MaxResults 100
    # Select one identity record, save it as find-record.json, then request details:
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context.ps1" `
        -Operation objectDetails -UnityProjectRoot $unityProjectRoot -TargetJsonPath '<find-record.json>' -StatusToken $statusToken
}
finally {
    Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue
}

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context.ps1" `
    -Operation maintainArtifacts -UnityProjectRoot $unityProjectRoot -PruneArtifacts -PruneDryRun
```

Two complete saved scenes, matched by hierarchy path:

```json
{"schemaVersion":"3.0","requestId":"scenes-01","operation":"compareScenes","query":{"leftScenePath":"Assets/Game/Scenes/Main.unity","rightScenePath":"Assets/Game/Scenes/MainVariant.unity","absoluteTolerance":0.00001},"limits":{"maxHierarchyDepth":32,"maxResults":500}}
```

Bounded saved working-tree diff (separate from Editor provenance and unsaved changes):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-unity-vcs-diff.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Game/Scenes/Main.unity' -MaxGroups 50 -MaxPropertiesPerGroup 20
```

Deterministic staged-index diff with a conservative impact summary:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-unity-vcs-diff.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Game/Scenes/Main.unity' -Source Index -IncludeImpactSummary
```

Index mode reads exact staged blobs. CLI comparisons use temporary snapshot commits and remove their object database afterward. No refs, repository index, authored files, or permanent objects change. The serialized reader supplements truncated CLI values and returns exact authored prefab overrides.

Related query session (one status barrier, no manual token copying):

```powershell
$sessionQueries = Join-Path $env:TEMP 'scene-context-session.json'
@'
[
  {
    "operation": "findObjects",
    "queryFile": "C:\\work\\find-gameplay.json",
    "limits": { "maxResults": 100 }
  },
  {
    "operation": "batchObjectDetails",
    "queryFile": "C:\\work\\known-targets.json",
    "limits": { "maxSerializedNodes": 1200, "maxArrayElements": 12 },
    "timeoutSeconds": 45
  },
  {
    "operation": "sceneWiringSummary",
    "queryFile": "C:\\work\\wiring.json",
    "limits": { "maxResults": 200 }
  }
]
'@ | Set-Content -LiteralPath $sessionQueries -Encoding UTF8

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context-session.ps1" `
    -UnityProjectRoot $unityProjectRoot -QueriesJsonPath $sessionQueries -FinalStatusCheck
```

Each `queryFile`, `targetFile`, and `limitsFile` contains only its operation-specific JSON object. The session wrapper returns one object with `status`, `queries`, aggregate `timings`, `provenance`, and `errors`. Its default maximum is 12 operations; use `-MaxOperations` to choose a smaller bound.

Use `QueryJsonPath` for focused scene-wiring requests. Native argument forwarding can strip JSON quotes when a nested PowerShell command passes `-QueryJson`; a UTF-8 file preserves spaces, quotes, arrays, and nested objects. The helper adds the request envelope and writes it under `$unityProjectRoot\Library\AgentContext\Requests\`; do not add `schemaVersion` or `requestId` to the query file.

For a copied identity record, pass it directly instead of retyping a long `globalObjectId`:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\invoke-agent-context.ps1" `
    -Operation objectDetails -UnityProjectRoot $unityProjectRoot -TargetJsonPath '<find-record.json>' -StatusToken $statusToken -MaxSerializedNodes 1200
```

To disambiguate nested wrapper repositories before querying:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\scripts\show-unity-context-paths.ps1" -StartPath '<wrapper-or-repository>'
```

Search JSONL results with a bound, never wholesale:

```powershell
rg -n -m 20 'NarrationCue|AudioSource' 'Library/AgentContext/Results/<request>.scene-components.jsonl'
```
# Saved context in 3.4

Start with `invoke-unity-asset-context.ps1 -UnityProjectRoot <root> -AssetPath Assets/Main.unity`, then select returned fileIDs and field paths. Use `invoke-unity-change-summary.ps1 -UnityProjectRoot <root>` for a commit candidate and `invoke-unity-conflict-context.ps1 -UnityProjectRoot <root>` for a conflict inventory. Read [serialized-analysis-contract.md](serialized-analysis-contract.md) for historical sources, compact projections, and focused examples. Editor examples below retain schema 3.0.
