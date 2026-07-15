# Query examples

Fresh status:

```json
{"schemaVersion":"2.0","requestId":"status-20260715-01","operation":"editorStatus","query":{},"limits":{}}
```

Scene discovery and bounded search:

```json
{"schemaVersion":"2.0","requestId":"cwp-scene-01","operation":"sceneIndex","query":{"scenePath":"Assets/Bruce Power/CWP/Scenes/CWP.unity","componentTypeContains":"Narration"},"limits":{"maxResults":2000}}
```

```powershell
rg -n -m 20 'NarrationCue|NarrationAudioPlayer' 'AgentContext/Results/cwp-scene-01.scene-components.jsonl'
rg -n -m 20 'Control Panel' 'AgentContext/Results/cwp-scene-01.scene-objects.jsonl'
```

Focused object:

```json
{"schemaVersion":"2.0","requestId":"object-01","operation":"objectDetails","query":{"scenePath":"Assets/Bruce Power/CWP/Scenes/CWP.unity","globalObjectId":"GlobalObjectId_V1-..."},"limits":{"maxSerializedNodes":1200,"maxArrayElements":24}}
```

Asset index:

```json
{"schemaVersion":"2.0","requestId":"assets-01","operation":"assetIndex","query":{"assetRoots":["Assets/Bruce Power/CWP"],"assetFilters":["t:ScriptableObject","t:AudioClip"],"pathContains":"Narration"},"limits":{"maxResults":500}}
```

Prefab child query/details:

```json
{"schemaVersion":"2.0","requestId":"prefab-query-01","operation":"prefabQuery","query":{"assetPath":"Assets/Bruce Power/CWP/Prefabs/Example.prefab","componentTypeContains":"AudioSource"},"limits":{"maxResults":500}}
```

```json
{"schemaVersion":"2.0","requestId":"prefab-child-01","operation":"prefabDetails","query":{"assetPath":"Assets/Bruce Power/CWP/Prefabs/Example.prefab","indexedPath":"0/2/1"},"limits":{"maxSerializedNodes":1000}}
```

Reference search:

```json
{"schemaVersion":"2.0","requestId":"refs-01","operation":"referenceSearch","query":{"scenePath":"Assets/Bruce Power/CWP/Scenes/CWP.unity","targetAssetPath":"Assets/Bruce Power/CWP/Data/Narration.asset","fieldPathContains":"cue"},"limits":{"maxResults":100,"maxSerializedNodes":20000}}
```
