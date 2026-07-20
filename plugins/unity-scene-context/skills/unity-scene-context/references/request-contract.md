# Request and response contract

Schema `2.1` is required. Schema `2.0` requests are rejected with upgrade guidance.

```json
{"schemaVersion":"2.1","requestId":"unique-id","operation":"sceneIndex","query":{},"limits":{"maxResults":5000,"maxSerializedNodes":2000,"maxNestingDepth":8,"maxArrayElements":24,"maxStringLength":500}}
```

Request files are UTF-8, written atomically to `AgentContext/Requests/<requestId>.request.json`, and never reuse an ID. IDs contain only letters, digits, `-`, and `_`. Paths must stay under `Assets/`.

## Queries and projections

- Object identities: prefer `globalObjectId`; otherwise use `indexedPath`. `objectPath` and `objectName` must resolve uniquely.
- Asset discovery: `assetRoots`, `assetFilters`, `pathContains`, and `typeContains`.
- Compact default projections: `hierarchy`, `transform`, and `components`.
- Explicit core projections: `physics`, `events`, `references`, `rendering`, `serializedFields`, `prefabOverrides`, or `all`. Dotted aliases remain accepted.
- Adapter projections: names advertised by fresh `editorStatus.capabilities.adapterProjections`; names are case-insensitive and namespaced, such as `xri.interactable`.
- `references` and `serializedFields` are disjoint. Object-reference properties occur only in `references`; scalar and container data occur only in `serializedFields`.
- Descendant search: `componentTypes`, optional `componentScope` (`rootAndDescendants`, the default, or `descendants`), and optional `componentMatchMode` (`assignable`, the default, or `exact`). Fully qualified type names are preferred. A simple name is accepted only when unique. Interfaces and base component types match implementations/derived types in assignable mode.
- Comparison: `left`, `right`, `compareScope` (`target` or `subtree`), and optional invariant numeric `absoluteTolerance`/`relativeTolerance` (both default `1e-5`). Objects match first by identical stable ID where applicable, otherwise relative indexed path; components match by fully qualified type plus same-type ordinal; fields match by property path.

Limits use positive values or defaults. `maxResults` bounds returned collections/differences; `maxHierarchyDepth` bounds hierarchy traversal. Counts report exact `omitted` when known, `hasMore`, and warnings.

## Operations

- `editorStatus`, `refreshAssets`
- `sceneIndex`, `assetIndex`
- `objectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`
- `referenceSearch`, `compareObjects`, `descendantComponents`
- `maintainArtifacts` for explicit pruning only

`editorStatus.capabilities` advertises request/output schemas, operations, core projections, adapter names/versions/categories/component types, component matching modes, feature flags, and provider warnings. Clients negotiate this record rather than requiring an exact exporter implementation version.

## Artifacts, fingerprints, and provenance

`AgentContext/artifact-manifest.json` atomically catalogs request/operation/fingerprint, normalized project and content identities, Editor session, timestamps, response/result paths, sizes, status, provenance, supersession/shared-result data, and reference counts. Exporter writes and pruning share an exclusive lock.

Fingerprints use `SHA256`, algorithm version `2`, over a property-order-independent canonical request (excluding `requestId`, applying defaults, sorting set-like projections/types/filters/roots, and including limits), normalized project identity, Unity/exporter/schema versions, Editor session, and operation content identities. Saved assets/scenes use Unity dependency hashes; dirty loaded scenes use a canonical live-object hash. Inputs are echoed for diagnosis.

Provenance is exactly:

- `live`: newly exported from verified Editor state.
- `cached`: exact fingerprint reused within the verified live Editor session.
- `staleCached`: client-side offline fallback; never runtime-fresh.

Responses include `requestedProjections`, `completedProjections`, `partialProjections`, and structured `projectionWarnings`. Provider failures affect only that adapter projection.

## Explicit maintenance

Nothing is pruned automatically. Submit `maintainArtifacts` with `maintenance.prune: true`; defaults are 30 retention days and 200 request groups. `dryRun` reports candidates without deleting them. Retained references protect shared result files; readiness data and active requests are never removed.

```json
{"schemaVersion":"2.1","requestId":"prune-preview-01","operation":"maintainArtifacts","query":{},"limits":{},"maintenance":{"prune":true,"dryRun":true,"retentionDays":30,"maxRequestGroups":200}}
```

Responses live under `AgentContext/Responses/` and echo timestamps, request, fingerprint/version/identity inputs, session/process/project data, provenance, output paths/metadata, counts, warnings, and errors. Open only exact `outputPaths`; never open a large JSONL result wholesale.

If the schema is incompatible, pull the repository and run:

```powershell
& '<plugin>/skills/unity-scene-context/scripts/install-project.ps1' -UnityProjectRoot '<unity-project>' -Force
```

Then focus Unity, wait for compilation, and request a fresh `editorStatus`.
