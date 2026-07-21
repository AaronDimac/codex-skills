# Query examples

Fresh capability/status barrier:

```json
{"schemaVersion":"2.2","requestId":"status-01","operation":"editorStatus","query":{},"limits":{}}
```

Compact object details (defaults to hierarchy, transform, and components):

```json
{"schemaVersion":"2.2","requestId":"object-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"limits":{"maxSerializedNodes":1200}}
```

Explicit Inspector/reference projections:

```json
{"schemaVersion":"2.2","requestId":"inspector-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","indexedPath":"0/2","include":["hierarchy","components","serializedFields","references","events"],"fieldPaths":["m_SomeComponent.settings"]},"limits":{"maxSerializedNodes":2000,"maxArrayElements":24}}
```

Deterministic scene-to-prefab comparison with tolerance and truncation:

```json
{"schemaVersion":"2.2","requestId":"compare-01","operation":"compareObjects","query":{"compareScope":"subtree","absoluteTolerance":0.00001,"relativeTolerance":0.00001,"include":["hierarchy","transform","components","physics","references"],"left":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"right":{"assetPath":"Assets/Game/Prefabs/Lamp.prefab","indexedPath":"0/2"}},"limits":{"maxHierarchyDepth":8,"maxResults":500}}
```

Assignable descendant/interface search (inactive objects and disabled components are included; missing scripts are reported separately):

```json
{"schemaVersion":"2.2","requestId":"components-01","operation":"descendantComponents","query":{"scenePath":"Assets/Game/Scenes/Main.unity","rootIndexedPath":"0/1","componentTypes":["UnityEngine.Collider","Game.IInteractable"],"componentScope":"rootAndDescendants","componentMatchMode":"assignable"},"limits":{"maxResults":500,"maxHierarchyDepth":16}}
```

Custom adapter projection (only when advertised by `editorStatus`):

```json
{"schemaVersion":"2.2","requestId":"xri-01","operation":"objectDetails","query":{"assetPath":"Assets/Game/Prefabs/Grab.prefab","indexedPath":"0","include":["hierarchy","components","xri.interactable"]},"limits":{}}
```

Explicit dry-run prune with locked defaults:

```json
{"schemaVersion":"2.2","requestId":"prune-preview-01","operation":"maintainArtifacts","query":{},"limits":{},"maintenance":{"prune":true,"dryRun":true,"retentionDays":30,"maxRequestGroups":200}}
```

PowerShell helper:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\invoke-agent-context.ps1 -Operation findObjects -UnityProjectRoot C:\Game\MyProject -QueryJsonPath C:\tmp\find-query.json -LimitsJsonPath C:\tmp\find-limits.json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\invoke-agent-context.ps1 -Operation maintainArtifacts -UnityProjectRoot C:\Game\MyProject -PruneArtifacts -PruneDryRun
```

Search JSONL results with a bound, never wholesale:

```powershell
rg -n -m 20 'NarrationCue|AudioSource' 'AgentContext/Results/<request>.scene-components.jsonl'
```
