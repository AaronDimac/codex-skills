---
name: unity-scene-context
description: Query Unity Editor scene hierarchies, GameObjects, components, prefabs, ScriptableObjects, asset catalogs, Inspector projections, UnityEvents, and serialized references without opening large Unity YAML files. Use when Unity scene, prefab, asset, hierarchy, Inspector, or reference context is needed for code work or scene-wiring diagnosis.
---

# Unity Scene Context

Use the Editor-only v2 exporter as a read-only query service.

## Route the query

1. Find the Unity project root containing `Assets/`, `Packages/`, and `ProjectSettings/`.
2. Search C# first with `rg --glob '*.cs'`.
3. Search existing `AgentContext/Results/*.jsonl` indexes with bounded commands such as `rg -n -m 20 'TypeOrName' <index>`.
4. Identify a target by `globalObjectId` when available, otherwise by `indexedPath`. Treat display-name hierarchy paths as informational.
5. Submit a focused request only when the indexes do not answer the question.
6. Read `AgentContext/Responses/<requestId>.response.json`, then open only its exact `outputPaths`.

Never open a large `.jsonl` index wholesale. Never inspect `.unity`, `.prefab`, `.asset`, `.mat`, `.controller`, or `.anim` YAML unless the user explicitly requests it.

## Use v2 requests

Write requests atomically as `AgentContext/Requests/<requestId>.request.json`. Use a unique ID containing only letters, digits, `-`, or `_`; the filename ID must equal the envelope `requestId`.

Read [references/request-contract.md](references/request-contract.md) before creating a request. Read [references/examples.md](references/examples.md) for operation examples and bounded `rg` commands. Read [references/troubleshooting.md](references/troubleshooting.md) only for failures, stale status, compilation, or missing responses.

Supported operations are `editorStatus`, `refreshAssets`, `sceneIndex`, `assetIndex`, `objectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`, and `referenceSearch`.

## Preserve project state

- Treat scenes, prefabs, and assets as read-only context.
- Do not create, modify, move, rename, or delete Unity assets while gathering context.
- Request non-active scenes by `scenePath`; the exporter loads them additively, exports without saving, and closes only scenes it loaded.
- Apply explicit roots and filters before result limits. Treat an invalid explicit asset root as an error; never broaden it to all `Assets`.
- Increase limits only after a response reports omissions, `hasMore`, or truncation warnings.

## Verify the Editor

Treat every cached result, including an earlier editor-status result, as a hint only. To prove this Unity Editor is open and idle, submit a new unique `editorStatus` request and require a successful response whose request ID, timestamps, process/session identity, and project path match the new request.

After changing exporter C# code, submit `refreshAssets`, wait for compilation to finish, then submit a fresh `editorStatus` request as the idle barrier before relying on new exports.

If no Editor instance is available, batch mode may process one envelope with:

`Unity.exe -batchmode -quit -projectPath <project-root> -executeMethod AgentContext.Editor.AgentSceneSnapshotExporter.ProcessRequestForAgent -agentRequestPath <absolute-request-path>`

Do not use batch mode when the project is already open in another Editor.
