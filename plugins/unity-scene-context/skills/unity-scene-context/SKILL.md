---
name: unity-scene-context
description: Inspect saved, staged, and historical Unity scenes, prefabs, and serialized assets on Windows, Linux, or macOS, or query a local Unity Editor (experimental on macOS/Linux). Exclude source-only C# questions and cross-host Editor access.
---

# Unity Scene Context

Use PowerShell **7.6+** (`pwsh`). Keep saved, staged, historical, and live Editor evidence distinct. Work read-only when gathering context. Saved inspection supports Windows x64, Linux x64, and macOS ARM64 without Unity Editor, Pipeline, or the exporter. Working-tree inspection works without Git. Staged, historical, and VCS queries require Git.

## Live Editor

For current questions, start with the local Editor. Get compact evidence for a named scene or prefab object:

```powershell
& "<skill>/scripts/invoke-unity-live-evidence.ps1" -UnityProjectRoot "<root>" -AssetPath "Assets/Example.prefab" -ObjectName "Start Button" -View Callback
```

For current local coordinates use **`-View Transform`** with the scene path. Compare its rounded display values against the saved `objectNames` query below. Check indexed paths and duplicates before pairing. Use `-View PrefabSource` for the immediate source path and GUID. Repeat on the returned prefab for a nested source. Callback results include IDs, event, method, mode, target path and receiver script when resolved. Methods may be inherited. Add `-LocalFileIds` for fileIDs. Missing IDs or scripts are unknown. The helper checks Editor freshness.

For live values, run `scripts/invoke-agent-context.ps1 -UnityProjectRoot "<root>" -Operation objectDetails -QueryJson '{"scenePath":"Assets/Main.unity","objectName":"Player","componentTypes":["Health"],"include":["serializedFields"],"fieldPaths":["speed"]}'`. Use the serialized path without a component prefix. Select `references` for object links. For prefabs use `prefabDetails` and `assetPath`. Read only returned `outputPaths`. Use `editorStatus` for loaded scenes and dirty flags. See the [Editor workflow](references/live-editor-workflow.md) for discovery and recovery.

For related live reads, use `scripts/invoke-agent-context-session.ps1` to reuse the readiness token. Add `-BatchInspectorQueries` to group compatible adjacent scene object queries and check each returned object's error. Read temporary outputs promptly. Use `-KeepArtifacts` only when you need [retained history](references/request-contract.md#explicit-maintenance).

## Saved workflows

For simple authored names or counts, search anchored fields in the requested file. For two closely related files, try a bounded `git diff --no-index` first (exit 1 means differences). Check object IDs, parents and references before inferring a match. Avoid broad searches for common fields. Saved files cannot establish unsaved state.

For parents, duplicate names, Transform IDs or saved positions, batch exact names in one call. Compare saved coordinates with live evidence separately.

```powershell
& "<skill>/scripts/invoke-unity-asset-context.ps1" -UnityProjectRoot (Get-Location).Path -AssetPath "Assets/Main.unity" -QueryJson '{"objectNames":["Player","Camera"]}'
```

Each match identifies a non-stripped GameObject. Check coverage before counting. A missing parent is unknown unless parentTransformFileID is "0". Use the project root and project-relative paths. Replace the query for other inspections. Avoid an unfiltered first page. Default is working tree. Use `-Source Index` for staged bytes or `-Source Revision -Revision <ref>` for history.

- **UnityEvent callbacks:** pass `-QueryJson '{"callback":{"ownerName":"Start Button"}}'`. If known, pass the exact `sourceFileID` or add a `method` filter. Results include static arguments when serialized; check their state before interpreting them. Follow the returned listener target and owner in the same snapshot. Report ambiguity when multiple matches fit.
- **Prefab sources:** pass `-QueryJson '{"prefabSources":{}}' -ResolveReferences`. Use `instanceFileID` or `guid` to narrow the edges. Keep the instance and source-reference fileIDs distinct. For a nested source, query the resolved prefab at the same snapshot and reuse verified edges when asked for the chain.
- **Other inspection:** select known fileIDs with `-QueryJson '{"identities":["123"],"fieldPaths":["m_Enabled"]}'`. Saved queries do not accept live `objectDetails` selectors. Use `-ResolveReferences` only when an external asset path matters.
- **Changes:** for a small change use `git diff -U0 HEAD -- <asset>` or two revisions. For each changed line verify the closest preceding `--- !u!class &fileID` header in that side's full file. Hunk labels and nearby references can misidentify the component. For structured differences use `scripts/invoke-unity-vcs-diff.ps1` (default HEAD to worktree, or `-Source Revision -FromRef <old> -ToRef <new>`). If child process pipes are denied, use direct Git. For an inventory use `scripts/invoke-unity-change-summary.ps1`. Static impact is a lower bound.
- **Conflicts:** use `scripts/invoke-unity-conflict-context.ps1` to compare Git stages. Context gathering leaves conflicts and Git configuration untouched.

Narrow queries before raising budgets. Missing or incomplete evidence can’t establish absence. If a helper can’t answer, read only the relevant record in the selected file or Git blob. Search by the exact callback method or GameObject name, or use anchored `m_SourcePrefab` or an exact GUID with capped results. Keep context to the matching record and verify its identity. [Saved query syntax, provenance, and limits](references/serialized-analysis-contract.md)

## Live Editor, setup, and benchmarking

- For installation and dependency decisions, read the [CLI and Pipeline compatibility guide](references/cli-compatibility.md). Install or replace dependencies only when requested.
- For an explicitly requested benchmark, read the [benchmark guide](references/benchmark.md). The workflow launcher compares an isolated dry control with a Scene Context worker.
