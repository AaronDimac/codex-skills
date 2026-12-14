# Query examples

## Saved asset context without Unity dependencies

These commands read authored bytes on disk. They need PowerShell and the skill only; no Editor, exporter, Unity CLI, or Pipeline setup is involved. The default source is the working tree, so basic inspection also works outside a Git repository.

```powershell
$skillDirectory = '<skill-directory>'
$unityProjectRoot = '<unity-project-root>'

# Discover objects in a saved scene or prefab.
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-asset-context.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity'

# Replace the placeholder with the component fileID returned by discovery.
$queryPath = (New-TemporaryFile).FullName
try {
    @'
{"identities":["<fileID-from-discovery>"],"projections":["references","events"]}
'@ | Set-Content -LiteralPath $queryPath -Encoding utf8NoBOM

    # Follow up with selected authored references and UnityEvents.
    pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-asset-context.ps1" `
        -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity' -QueryJsonPath $queryPath
}
finally {
    Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue
}
```

Git-backed source selection and comparisons also work without Unity dependencies, but require a Git repository:

```powershell
# Read the exact staged asset bytes.
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-asset-context.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity' -Source Index

# Compare saved revisions.
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-vcs-diff.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity' `
    -Source Revision -FromRef 'HEAD~1' -ToRef HEAD
```

The Editor examples require an open local Editor with the exporter activated. For a named object's callbacks or immediate prefab source, start with the compact helper in the [live Editor workflow](live-editor-workflow.md#query-workflows).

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
{"schemaVersion":"3.0","requestId":"xri-01","operation":"prefabDetails","query":{"assetPath":"Assets/Game/Prefabs/Grab.prefab","indexedPath":"0","include":["hierarchy","components","xri.interactable"]},"limits":{}}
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

    pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-agent-context.ps1" `
        -Operation findObjects -UnityProjectRoot $unityProjectRoot -QueryJsonPath $queryPath -MaxResults 100
}
finally {
    Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue
}
```

Open the returned `outputPaths` entry, select one JSONL identity record, and save that record to a temporary JSON file. Pass its path to the next query, which checks Editor status again.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-agent-context.ps1" `
    -Operation objectDetails -UnityProjectRoot $unityProjectRoot -TargetJsonPath '<find-record.json>'
```

For explicit artifact maintenance, preview pruning with a dry run.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-agent-context.ps1" `
    -Operation maintainArtifacts -UnityProjectRoot $unityProjectRoot -PruneArtifacts -PruneDryRun
```

Two complete saved scenes, matched by hierarchy path:

```json
{"schemaVersion":"3.0","requestId":"scenes-01","operation":"compareScenes","query":{"leftScenePath":"Assets/Game/Scenes/Main.unity","rightScenePath":"Assets/Game/Scenes/MainVariant.unity","absoluteTolerance":0.00001},"limits":{"maxHierarchyDepth":32,"maxResults":500}}
```

Bounded saved working-tree diff (separate from Editor provenance and unsaved changes):

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-vcs-diff.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Game/Scenes/Main.unity' -MaxGroups 50 -MaxPropertiesPerGroup 20
```

Deterministic staged-index diff with a conservative impact summary:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-unity-vcs-diff.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Game/Scenes/Main.unity' -Source Index -IncludeImpactSummary
```

Index mode reads exact staged blobs. CLI comparisons use temporary snapshot commits in a standalone disposable Git repository. The serialized reader supplies truncated CLI values and returns exact authored prefab overrides.

For related queries, prepare the three JSON files below in one directory. Run this example from that directory to share one status check across the queries. PowerShell handles path escaping when it writes the session file.

```powershell
$sessionQueries = [IO.Path]::GetTempFileName()
$queries = @(
    @{
        operation = 'findObjects'
        queryFile = (Resolve-Path -LiteralPath './find-gameplay.json').Path
        limits = @{ maxResults = 100 }
    }
    @{
        operation = 'batchObjectDetails'
        queryFile = (Resolve-Path -LiteralPath './known-targets.json').Path
        limits = @{ maxSerializedNodes = 1200; maxArrayElements = 12 }
        timeoutSeconds = 45
    }
    @{
        operation = 'sceneWiringSummary'
        queryFile = (Resolve-Path -LiteralPath './wiring.json').Path
        limits = @{ maxResults = 200 }
    }
)
ConvertTo-Json -InputObject $queries -Depth 5 | Set-Content -LiteralPath $sessionQueries -Encoding UTF8

pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/invoke-agent-context-session.ps1" `
    -UnityProjectRoot $unityProjectRoot -QueriesJsonPath $sessionQueries -FinalStatusCheck
```

Each `queryFile`, `targetFile`, and `limitsFile` contains only its operation-specific JSON object. The session wrapper returns one object with `status`, `queries`, aggregate `timings`, `provenance`, and `errors`. Its default maximum is 12 operations; use `-MaxOperations` to choose a smaller bound.

Use `QueryJsonPath` for focused scene-wiring requests. Native argument forwarding can strip JSON quotes when a nested PowerShell command passes `-QueryJson`; a UTF-8 file preserves spaces, quotes, arrays, and nested objects. The helper adds the request envelope and writes it under `$unityProjectRoot/Library/AgentContext/Requests/`; do not add `schemaVersion` or `requestId` to the query file.

To disambiguate nested wrapper repositories before querying:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/scripts/show-unity-context-paths.ps1" -StartPath '<wrapper-or-repository>'
```

Search JSONL results with a bound, never wholesale:

```powershell
rg -n -m 20 'NarrationCue|AudioSource' 'Library/AgentContext/Results/<request>.scene-components.jsonl'
```
## More saved context workflows

Use `invoke-unity-change-summary.ps1 -UnityProjectRoot <root>` for a commit candidate and `invoke-unity-conflict-context.ps1 -UnityProjectRoot <root>` for a conflict inventory. Both require Git but no Unity Editor, exporter, CLI, or Pipeline. Read [serialized-analysis-contract.md](serialized-analysis-contract.md) for historical sources, compact projections, and focused examples.
