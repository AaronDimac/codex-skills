# Query examples

Fresh status:

```json
{"schemaVersion":"2.0","requestId":"status-20260715-01","operation":"editorStatus","query":{},"limits":{}}
```

Scene discovery and bounded search:

```json
{"schemaVersion":"2.0","requestId":"gameplay-scene-01","operation":"sceneIndex","query":{"scenePath":"Assets/Game/Scenes/Main.unity","componentTypeContains":"Narration"},"limits":{"maxResults":2000}}
```

```powershell
rg -n -m 20 'NarrationCue|NarrationAudioPlayer' 'AgentContext/Results/gameplay-scene-01.scene-components.jsonl'
rg -n -m 20 'Control Panel' 'AgentContext/Results/gameplay-scene-01.scene-objects.jsonl'
```

Focused object:

```json
{"schemaVersion":"2.0","requestId":"object-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"limits":{"maxSerializedNodes":1200,"maxArrayElements":24}}
```

Asset index:

```json
{"schemaVersion":"2.0","requestId":"assets-01","operation":"assetIndex","query":{"assetRoots":["Assets/Game"],"assetFilters":["t:ScriptableObject","t:AudioClip"],"pathContains":"Narration"},"limits":{"maxResults":500}}
```

Prefab child query/details:

```json
{"schemaVersion":"2.0","requestId":"prefab-query-01","operation":"prefabQuery","query":{"assetPath":"Assets/Game/Prefabs/Example.prefab","componentTypeContains":"AudioSource"},"limits":{"maxResults":500}}
```

```json
{"schemaVersion":"2.0","requestId":"prefab-child-01","operation":"prefabDetails","query":{"assetPath":"Assets/Game/Prefabs/Example.prefab","indexedPath":"0/2/1"},"limits":{"maxSerializedNodes":1000}}
```

Reference search:

```json
{"schemaVersion":"2.0","requestId":"refs-01","operation":"referenceSearch","query":{"scenePath":"Assets/Game/Scenes/Main.unity","targetAssetPath":"Assets/Game/Data/Narration.asset","fieldPathContains":"cue"},"limits":{"maxResults":100,"maxSerializedNodes":20000}}
```

Selective detail projection:

```json
{"schemaVersion":"2.0","requestId":"physics-01","operation":"objectDetails","query":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-...","include":["hierarchy","transform","components","physics","events"]},"limits":{"maxSerializedNodes":500}}
```

Independent scene/prefab comparison:

```json
{"schemaVersion":"2.0","requestId":"compare-01","operation":"compareObjects","query":{"compareScope":"subtree","include":["hierarchy","transform","components","physics","events","references","prefabOverrides"],"left":{"scenePath":"Assets/Game/Scenes/Main.unity","globalObjectId":"GlobalObjectId_V1-..."},"right":{"assetPath":"Assets/Game/Prefabs/Lamp.prefab","indexedPath":"0/2"}},"limits":{"maxHierarchyDepth":8,"maxSerializedNodes":2000,"maxResults":500}}
```

Rooted physics/component search:

```json
{"schemaVersion":"2.0","requestId":"colliders-01","operation":"descendantComponents","query":{"scenePath":"Assets/Game/Scenes/Main.unity","rootGlobalObjectId":"GlobalObjectId_V1-...","componentTypes":["UnityEngine.Collider"],"componentScope":"rootAndDescendants"},"limits":{"maxResults":500,"maxHierarchyDepth":16}}
```

For the PowerShell wrapper, pass the query and limits as JSON strings:

```powershell
& .\scripts\invoke-agent-context.ps1 -Operation descendantComponents -ProjectRoot C:\Game\MyProject -QueryJson '{"scenePath":"Assets/Game/Scenes/Main.unity","rootIndexedPath":"0/1","componentTypes":["UnityEngine.Collider"]}'
```
