# Request and response contract

Every request is UTF-8 JSON:

```json
{"schemaVersion":"2.0","requestId":"unique-id","operation":"sceneIndex","query":{},"limits":{"maxResults":5000,"maxSerializedNodes":2000,"maxNestingDepth":8,"maxArrayElements":24,"maxStringLength":500}}
```

Omit or set non-positive limits to use defaults. `maxResults` bounds returned collections. Detail requests share one global node budget. Large arrays return the first `maxArrayElements` entries and report original, returned, and omitted element counts.

Query fields:

- Scene: `scenePath`.
- Asset: `assetPath`.
- Asset discovery: `assetRoots`, `assetFilters`, `pathContains`, `typeContains`.
- Object identity: `globalObjectId`, `indexedPath`, `objectPath`, `objectName`.
- Index/prefab root: `rootGlobalObjectId`, `rootIndexedPath`, `rootPath`.
- Filters: `componentTypeContains`, `fieldPathContains`.
- Reference target: `targetAssetPath` or `targetGlobalObjectId`.

All supplied Unity paths and roots must be under `Assets/`. The exporter rejects `Packages/` and every other project folder rather than broadening or redirecting a query.

Prefer stable identities. Ambiguous name/display-path requests return candidates.

Operations and outputs under `AgentContext/Results/`:

- `editorStatus` -> `<id>.editor-status.json`
- `refreshAssets` -> `<id>.refresh-assets.json`
- `sceneIndex` -> `<id>.scene-objects.jsonl`, `<id>.scene-components.jsonl`
- `assetIndex` -> `<id>.assets.jsonl`
- `objectDetails` -> `<id>.object-details.json`
- `assetDetails` -> `<id>.asset-details.json`
- `prefabQuery` -> `<id>.prefab-objects.jsonl`
- `prefabDetails` -> `<id>.prefab-details.json`
- `referenceSearch` -> `<id>.references.json`

Responses under `AgentContext/Responses/` echo the request and include request/start/completion timestamps, session/process identity, project path, success/error, exact output paths, counts, `hasMore`, and warnings. `omitted` is exact after a complete scan. When it cannot be exact, `hasMore` is true.

Before creating a request, require a matching `AgentContext/exporter-ready.json` preflight record from a live Unity process. This record proves the installed exporter compiled and its static initializer ran; it does not replace the fresh `editorStatus` idle barrier.

UnityEvent listener projection reads Unity's internal persistent-call property names. Treat warnings about a partial UnityEvent projection as a version-compatibility signal and preserve all other returned context.

Create requests atomically: write a same-directory temporary file that does not end in `.request.json`, then rename it. Never reuse a request ID.
