# Request and response contract

Schema `3.0` is required. Schema `2.x` requests are rejected with actionable reinstall guidance: reinstall the exporter with `install-project.ps1 -Force`.

The client runtime requires PowerShell 7.6+ Core on Windows x64, Linux x64, or macOS ARM64. Live queries on macOS/Linux remain experimental pending native Editor validation. Child helpers use the current PowerShell executable. Client freshness and timing checks preserve UTC/offset information for both string timestamps and parsed DateTime values. A fresh token remains fresh across local timezones; expired tokens remain rejected.

```json
{"schemaVersion":"3.0","requestId":"unique-id","operation":"findObjects","query":{"scenePath":"Assets/Game/Scenes/Main.unity","pathContains":"Gameplay","componentTypes":["UnityEngine.BoxCollider"]},"limits":{"maxResults":100}}
```

Request files are UTF-8, written atomically to `Library/AgentContext/Requests/<requestId>.request.json`, and never reuse an ID. IDs contain only letters, digits, `-`, and `_`. Paths must stay under `Assets/`. The project root is valid when it contains `Assets`, `Packages`, and `ProjectSettings`; the PowerShell clients expose an explicit `-AllowLegacyProjectRoot` override for supported legacy projects.

## Queries and projections

The exporter refreshes `exporter-ready.json` every five seconds of Editor update processing. Its additive health fields are `heartbeatAtUtc`, `isCompiling`, `isUpdating`, `isPlaying`, and `isProcessingRequest`; `readyAtUtc` remains the session initialization time. Readiness writes retry after failures. Only the main Editor attaches bridge polling or publishes readiness; asset import workers are excluded when the Editor exposes `AssetDatabase.IsAssetImportWorkerProcess`. This prevents worker session/PID records from replacing the main Editor identity. A heartbeat older than 20 seconds is diagnostically stale, not proof the Editor is closed. Heartbeat state is observational and never replaces a fresh status barrier. Older exporters without heartbeat fields report unknown health.

The Repair Bridge menu command reattaches polling, resets polling/health scheduling, and attempts a readiness write. It never clears in-flight requests or saves authored content. It requires a responsive Unity menu; it cannot repair a blocked Editor main thread.

Client diagnostics distinguish readable/missing/malformed readiness, project/schema agreement, recorded-process visibility and lookup errors, visible Unity process IDs (not project identity), and heartbeat age/state. An inaccessible PID does not prevent a fresh status request: the response, status details, and token must match the recorded session and process. Timeout exceptions retain category `response_timeout` and include bridge diagnostics. The diagnostic helper's optional `-Probe` uses the normal status barrier and reports response success independently of heartbeat health.

- Object identities: prefer `globalObjectId`; otherwise use `indexedPath`. `objectPath` and `objectName` must resolve uniquely.
- Asset discovery: `assetRoots`, `assetFilters`, `pathContains`, and `typeContains`.
- Compact default projections: `hierarchy`, `transform`, and `components`.
- Explicit core projections: `physics`, `events`, `references`, `rendering`, `serializedFields`, `prefabOverrides`, or `all`. Dotted aliases remain accepted.
- Adapter projections: names advertised by fresh `editorStatus.capabilities.adapterProjections`; names are case-insensitive and namespaced, such as `xri.interactable`.
- `references` and `serializedFields` are disjoint. Object-reference properties occur only in `references`; scalar and container data occur only in `serializedFields`.
- `references:summary` (also accepted as `keyReferences`) returns compact reference records in `referenceSummary` instead of full `SerializedField`/`ObjectReferenceInfo` trees. `events:summary` (also accepted as `eventSummary` or `unityEvents:summary`) returns compact wiring records in `eventSummary` instead of full `unityEvents` listeners and suppresses UnityEvent internal serialized nodes. Each record includes `listenerIndex`, source `componentType` and `eventPath`, target name/type/hierarchy/indexed path/component ordinal/asset path/global ID, `targetPathAmbiguous`, method, mode, and only the meaningful static argument. Exporter 3.4.1 adds `targetScriptPath` for a resolved MonoBehaviour receiver. It identifies the receiver's script, not necessarily the script declaring an inherited method. An empty or absent path means unavailable, including for native components and older exporters. These modes are useful when Inspector internals are large.
- Descendant search: `componentTypes`, optional `componentScope` (`rootAndDescendants`, the default, or `descendants`), and optional `componentMatchMode` (`assignable`, the default, or `exact`). Fully qualified type names are preferred. A simple name is accepted only when unique. Interfaces and base component types match implementations/derived types in assignable mode.
- `findObjects` requires at least one of `objectName`, `pathContains`, or `componentTypes`. Filters combine with AND; names are exact case-insensitive matches, hierarchy paths use normalized case-insensitive substrings, and component types use the same exact/assignable matching as descendant search. Multiple `componentTypes` use OR semantics by default; set `matchAll: true` to require every type on the same GameObject. `findObjects` rejects `include` because it always returns identity records in bounded `find-objects.jsonl`; use `objectDetails` or `batchObjectDetails` for projections. The default result limit is 100 and counts are exact.
- `sceneIndex` rejects `objectName`, `pathContains`, and `componentTypes`; use `findObjects` for focused discovery.
- `objectDetails` accepts `componentTypes` and `componentMatchMode` to select components. `fieldPaths` selects an exact serialized property path and all descendants, requires `serializedFields`, `references`, or `all` in `include`, and is applied before serialized-node budget consumption. Omit the component name from the property path. The one-shot and session clients reject missing or empty `include` locally with `invalid_field_paths` before sending the query.
- `batchObjectDetails` uses one `scenePath` and a non-empty `targets` array of identity records (`globalObjectId`, `indexedPath`, `objectPath`, or `objectName`). Common `include`, `fieldPaths`, `componentTypes`, and limits apply to every target; a target may override `componentTypes`. Each target gets one record, and unresolved targets are reported in that record instead of aborting the whole batch. A request is bounded to 256 targets.
- `sceneWiringSummary` accepts `componentTypes` and returns one compact record per matching GameObject. Its default projections are `identity`, `activeState`, `keyReferences`, and `eventSummary`; use `include` to select a subset. Component types use OR semantics by default, or object-level AND semantics with `matchAll: true`. It deliberately avoids full serialized UnityEvent arrays.
- Object comparison: `left`, `right`, `compareScope` (`target` or `subtree`), and optional invariant numeric `absoluteTolerance`/`relativeTolerance` (both default `1e-5`). Objects match first by identical stable ID where applicable, otherwise relative indexed path; components match by fully qualified type plus same-type ordinal; fields match by property path. UnityEvents produce one difference per listener. Scene-local targets compare by hierarchy path plus target component type/ordinal, asset targets by asset path and type, and ambiguous hierarchy paths use indexed paths with a warning; global IDs remain navigation metadata rather than cross-container equality keys.
- Whole-scene comparison: `compareScenes` requires `leftScenePath` and `rightScenePath`. It compares every root and descendant by normalized hierarchy path, reports duplicate paths in `ambiguousPaths`, ignores sibling reordering, and includes all core projections by default. `absoluteTolerance` defaults to `1e-5`; equivalent quaternion signs and wrapped Euler angles are normalized. Loaded dirty scenes are rejected so the result remains a saved-asset comparison.

Limits use positive values or defaults. `maxResults` bounds returned collections/differences; `maxHierarchyDepth` bounds hierarchy traversal. Counts report exact `omitted` when known, `hasMore`, and warnings.

## Operations

- `editorStatus`, `refreshAssets`
- `sceneIndex`, `assetIndex`
- `findObjects`, `objectDetails`, `batchObjectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`
- `referenceSearch`, `compareObjects`, `compareScenes`, `descendantComponents`
- `sceneWiringSummary`
- `maintainArtifacts` for explicit pruning only

`editorStatus.capabilities` advertises request/output schemas, operations, core projections, adapter names/versions/categories/component types, component matching modes, feature flags, and provider warnings. Clients negotiate this record rather than requiring an exact exporter implementation version. A successful status response also returns a base64 `statusToken` bound to the current Editor session, process, timestamp, and advertised operations; the PowerShell helper validates it before reusing it.

## Artifacts, fingerprints, and provenance

Exporter 3.5.1 keeps up to 32 reusable results in memory per Editor session. A hit requires the same fingerprint and existing outputs within five minutes of the original computation. Reuse updates eviction priority without extending that deadline. Inspector batches preserve target order. Project, hierarchy, play mode, undo and redo events clear the index. A domain reload starts a new session. Status, refresh and maintenance operations always run live in the Editor.

The exporter writes individual responses and results under `Library/AgentContext`. Live requests and offline lookup ignore legacy manifests. The 30-second status token checks Editor readiness independently of result age. During setup, `editorStatus -VerifyBundledExporter` requires both the live response and its status output to report the version in the bundled exporter source. Ordinary schema-compatible inspections do not require a version match.

Fingerprints use `SHA256`, algorithm version `2`, over a property-order-independent canonical request (excluding `requestId`, applying defaults, sorting set-like projections/types/filters/roots, and including limits), normalized project identity, Unity/exporter/schema versions, Editor session, and operation content identities. Saved assets/scenes use Unity dependency hashes; dirty loaded scenes use a canonical live-object hash. Inputs are echoed for diagnosis.

`contentIdentities[].live` means the identity uses a live-scene hash; it does not say whether a scene was loaded when queried. A clean loaded scene uses an asset dependency hash. `runtimeFresh` describes status-barrier verification, while `provenance` identifies newly computed or reused output. `sharedFromRequestId` identifies the earlier request when the exporter reused an artifact; a runtime-fresh result can still have cached provenance.

Provenance is exactly:

- `live`: newly computed by the Editor exporter.
- `cached`: exact fingerprint reused within the same Editor session.
- `staleCached`: client-side offline fallback; never runtime-fresh.

Responses include `requestedProjections`, `completedProjections`, `partialProjections`, and structured `projectionWarnings`. Provider failures affect only that adapter projection.

## Explicit maintenance

By default, responses have `transient: true`. Idle polls examine up to eight envelopes per pass with a five-millisecond soft budget. Status artifacts become eligible after one minute and other transient groups after five minutes. A cache hit renews the original files' reader grace period. Read results promptly. Closed or busy Editors can delay cleanup.

For later inspection, set top-level `keepArtifacts: true` or pass `-KeepArtifacts` to the single-query or session client. This computes independent output and excludes it from automatic cleanup. Status stays transient. Older responses without the transient flag also survive automatic cleanup. Use `-AllowCached` to opt into offline fallback.

To prune retained history explicitly, submit `maintainArtifacts` with `maintenance.prune: true`. The defaults keep up to 200 request groups from the last 30 days, plus groups within the five-minute reader grace period. Preview with `dryRun`. Maintenance reconstructs ownership from local responses and protects retained outputs. It leaves queued requests, readiness files, unclaimed results and legacy manifests alone.

```json
{"schemaVersion":"3.0","requestId":"prune-preview-01","operation":"maintainArtifacts","query":{},"limits":{},"maintenance":{"prune":true,"dryRun":true,"retentionDays":30,"maxRequestGroups":200}}
```

Responses live under `Library/AgentContext/Responses/` and echo timestamps, request, fingerprint/version/identity inputs, session/process/project data, active-scene path and dirty state, provenance, output paths/metadata, counts, warnings, and errors. Open only exact `outputPaths`; never open a large JSONL result wholesale.

If the schema is incompatible, pull the repository and run:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File '<plugin>/skills/unity-scene-context/scripts/install-project.ps1' -UnityProjectRoot '<unity-project>' -Force
```

Then focus Unity, wait for compilation, and request a fresh `editorStatus`.

Live requests use the bundled exporter with an open local Editor; neither Unity CLI nor Pipeline is required. Healthy queries and local-only diagnostics do not discover or invoke Unity CLI. After a recoverable status failure, unavailable CLI diagnostics leave the existing single bridge-only recovery allowance intact: a fresh exporter status barrier is still required before the query. A timed-out non-status query is never resubmitted. Optional dependencies are never installed during diagnostics or recovery.

## Optional CLI reliability metadata

One-shot recovery adds `cliRecovery` with the original failure, one attempt, diagnostics, and retry outcome. Session summaries add `cliRecovery` alongside existing `recoveryAttempted`/`recoveryAttempts`; CLI diagnostics and token refresh share one session allowance. Diagnostics include version classification, per-operation states, exact Editor identity, readiness outcome, console counts, warnings, notifications, and `durationMs`. These fields are additive under client summary version `1`; exporter schema `3.0` is unchanged. See [cli-compatibility.md](cli-compatibility.md). CLI readiness never establishes `runtimeFresh`.

CLI diagnostics additionally expose bounded `statusErrors` code/message records, nullable `blockedBy` level/title, and nullable `errorCategory`. `editor_blocked_by_dialog` requires a unique exact-project main Editor matching the expected PID. It stops readiness waiting and bridge retries while preserving the original failure; query timeouts keep `response_timeout`. Dialog resolution requires a new request and fresh exporter barrier.
