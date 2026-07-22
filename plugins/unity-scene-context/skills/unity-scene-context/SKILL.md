---
name: unity-scene-context
description: On Windows, query Unity Editor scene hierarchies, GameObjects, components, prefabs, ScriptableObjects, asset catalogs, Inspector projections, UnityEvents, and serialized references under Assets/ without opening large Unity YAML files. Use when Unity scene, prefab, asset, hierarchy, Inspector, or reference context is needed for code work or scene-wiring diagnosis.
---

# Unity Scene Context

Use the Windows-only Editor v2 exporter as a read-only query service. Inspect only files under `Assets/`; never query `Packages/` or other Unity project folders.

Keep these locations distinct:

- `$unityProjectRoot` is the Unity project directory containing `Assets/` and `ProjectSettings/`. It may be nested below the repository or wrapper directory.
- `$unityProjectRoot\Assets\Editor\AgentContext\` contains exporter C# sources.
- `$unityProjectRoot\AgentContext\` contains runtime readiness, requests, responses, and result indexes.
- The directory containing this `SKILL.md` is the skill directory, not the Unity project root.

## Run the preflight

Complete this preflight before creating any request:

1. Require Windows. Stop and explain that this workflow does not support other operating systems.
2. Resolve and store `$unityProjectRoot` first with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\resolve-unity-project-root.ps1" -StartPath "<start>"`. It validates an explicit root, searches ancestors and descendants to depth 4, normalizes one absolute result, and reports candidates when multiple projects exist. If `<start>` is a repository or wrapper directory, use the resolver's final absolute output as the root; do not substitute the current directory. Resolve it before exporter checks, relative paths, or `rg`; run project commands from that root and target its absolute `Assets` path.
3. Confirm all exporter sources exist under `Assets/Editor/AgentContext/`: `AgentSceneSnapshotExporter.cs`, `AgentSceneSnapshotExporter.Discovery.cs`, `AgentSceneSnapshotExporter.Artifacts.cs`, and `AgentContextProjectionProvider.cs`.
   - Check each absolute path directly with PowerShell `Test-Path -LiteralPath <path> -PathType Leaf`.
   - Do not use `rg`, `rg --files`, Git status, or another Git-aware file listing for this check. The project installer intentionally adds the exporter directory to Git's local exclude file, so those commands can hide files that physically exist.
   - Treat a source as missing only when the direct `Test-Path` check returns false.
   - If either source is missing:
     - Resolve the directory containing this `SKILL.md`, then resolve the bundled installer at `scripts/install-project.ps1`. Do not assume the Unity project contains the source repository or a Codex plugin cache.
     - Require that resolved installer path to exist. If it does not, stop and report that the skill installation is incomplete.
     - Give the user this exact command with absolute paths: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<installer-path>" -UnityProjectRoot "<project-root>"`. Run it only when the user asked to install or set up the exporter; otherwise ask the user to run or authorize it.
     - Repeat the direct `Test-Path` source check after installation. Do not continue if either source is still missing.
4. Read `$unityProjectRoot\AgentContext\exporter-ready.json` (not `Assets\Editor\AgentContext\`). Require its project path to match the project root and schema `2.3`; negotiate implementation details from a fresh `editorStatus.capabilities` response. When using the watcher, also require its process ID to identify a running Unity Editor process.
5. If the ready file is absent, stale, or mismatched, ask the user to keep Unity open and click or focus the Editor once. Wait for Unity to finish compiling, then repeat the preflight. Do not create a request until the ready file proves the exporter compiled and loaded.

The first activation may require this manual focus because Unity can defer refresh or compilation while the agent works in the background. Later requests normally run without it.

## Route the query

1. Search C# under `Assets/` first with `rg --glob '*.cs'`.
2. Search existing `$unityProjectRoot\AgentContext\Results\*.jsonl` indexes with bounded commands such as `rg -n -m 20 'TypeOrName' <index>`.
3. Identify a target by `globalObjectId` when available, otherwise by `indexedPath`. Treat display-name hierarchy paths as informational.
4. Submit a focused request only when the indexes do not answer the question.
5. Read `$unityProjectRoot\AgentContext\Responses\<requestId>.response.json`, then open only its exact `outputPaths`.

For scene-wiring verification, use `findObjects` to locate a display name or component, then use its returned `globalObjectId` or `indexedPath` in a focused `objectDetails` request with `events`, `references`, and any needed serialized projections. Do not treat an object name as unique evidence.

Never open a large `.jsonl` index wholesale. Never inspect `.unity`, `.prefab`, `.asset`, `.mat`, `.controller`, or `.anim` YAML unless the user explicitly requests it.

## Use v2 requests

Write requests atomically as `$unityProjectRoot\AgentContext\Requests\<requestId>.request.json`. Use a unique ID containing only letters, digits, `-`, or `_`; the filename ID must equal the envelope `requestId`.

References resolve beside this `SKILL.md`, never beneath `Assets/Editor/AgentContext`. Read [references/request-contract.md](references/request-contract.md) before creating a request. Read [references/examples.md](references/examples.md) for operation examples and bounded `rg` commands. Read [references/troubleshooting.md](references/troubleshooting.md) only for failures, stale status, compilation, or missing responses.

Supported operations are `editorStatus`, `refreshAssets`, `sceneIndex`, `findObjects`, `assetIndex`, `objectDetails`, `batchObjectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`, `referenceSearch`, `compareObjects`, `descendantComponents`, `sceneWiringSummary`, and explicit `maintainArtifacts` pruning.

For repeated requests, use the bundled `scripts/invoke-agent-context.ps1` helper. Always launch it through `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context.ps1" ...`; direct `& script.ps1` invocation can be blocked by the host execution policy. It discovers a nested Unity root, negotiates schema/capabilities, creates unique atomic envelopes, performs the fresh status barrier, waits for the response, and returns concise output metadata. The first call returns a short-lived `statusToken`; pass it to later calls with `-StatusToken` and the default 30-second freshness window to reuse the same session/idle negotiation. `-SkipStatusBarrier` is an explicit unsafe opt-out and reports that idle/play-mode state was not rechecked. Prefer `-QueryJsonPath` for any query containing strings, spaces, or nested objects; pass `-AllowCached` only when inspection of a non-runtime-fresh result is acceptable, and treat the resulting `staleCached` label as non-live.

The helper also accepts `-MaxResults`, `-MaxSerializedNodes`, `-MaxArrayElements`, `-MaxNestingDepth`, `-MaxStringLength`, and `-MaxHierarchyDepth` as typed alternatives to `-LimitsJson`. A copied identity record from `findObjects` or an index can be passed with `-TargetJson`/`-TargetJsonPath`; its `scenePath`, `globalObjectId`, or `indexedPath` values are merged into the query. To resolve nested wrapper repositories before any other command, run `scripts/show-unity-context-paths.ps1`; it prints both the installed skill directory and the actual Unity project root.

## Preserve project state

- Treat scenes, prefabs, and assets as read-only context.
- Do not create, modify, move, rename, or delete Unity assets while gathering context.
- Request non-active scenes by `scenePath`; the exporter loads them additively, exports without saving, and closes only scenes it loaded.
- Apply explicit roots and filters before result limits. Treat an invalid explicit asset root as an error; never broaden it to all `Assets`.
- Reject every scene, prefab, asset, root, or reference-target path outside `Assets/`, including `Packages/`.
- Increase limits only after a response reports omissions, `hasMore`, or truncation warnings.
- Omit `include` for the compact `hierarchy`, `transform`, and `components` default. Request `serializedFields`, `references`, physics/rendering/events, prefab overrides, `all`, or advertised adapter projections explicitly.
- Use `compareObjects` for a compact diff between independently resolved scene or prefab targets. It compares selected targets by default; set `compareScope` to `subtree` for a bounded relative-indexed-path hierarchy comparison.
- Use `descendantComponents` with `componentTypes` and `rootGlobalObjectId`, `rootIndexedPath`, or `rootPath`. The default scope includes the root; set `componentScope` to `descendants` to exclude it.

## Verify the Editor

Treat every cached result, including an earlier editor-status result, as a hint only. To prove this Unity Editor is open and idle, submit a new unique `editorStatus` request and require a successful response whose request ID, timestamps, process/session identity, and project path match the new request.

After changing exporter C# code, submit `refreshAssets`, wait for compilation to finish, then submit a fresh `editorStatus` request as the idle barrier before relying on new exports.

Treat UnityEvent projections as version-sensitive. Internal serialized field names can change between Unity versions; preserve partial results and report the exporter's warning instead of assuming an empty projection means there are no listeners.

If no Editor instance is available, batch mode may process one envelope with:

`Unity.exe -batchmode -quit -projectPath <project-root> -executeMethod AgentContext.Editor.AgentSceneSnapshotExporter.ProcessRequestForAgent -agentRequestPath <absolute-request-path>`

Do not use batch mode when the project is already open in another Editor.
