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

Use `-View PrefabSource` for the immediate source path and its GUID. For a nested source, repeat on the returned prefab. Callback results include global IDs, event, method, mode, and the target indexed path. Add `-LocalFileIds` when asked for fileIDs. A null fileID means the ID could not be verified in the queried container. The helper checks Editor freshness itself.

For other projections, call `scripts/invoke-agent-context.ps1` with `-UnityProjectRoot` and `-Operation prefabDetails -QueryJson '{"assetPath":"Assets/Example.prefab","objectName":"Receiver","include":["components"]}'`. Use `objectDetails` with `scenePath` for scene objects and `indexedPath` if known. Read only the returned `outputPaths`. See the [Editor workflow](references/live-editor-workflow.md) for broader queries and readiness recovery.

## Saved workflows

Use saved inspection when the Editor is unavailable or unresponsive, or when the question explicitly selects authored working-tree bytes, the Git index, or a historical revision.

Start with `scripts/invoke-unity-asset-context.ps1 -UnityProjectRoot "<root>" -AssetPath "<asset>"`. The default reads the working tree. Pass `-Source Index` for staged bytes or `-Source Revision -Revision <ref>` for history. Use absolute project roots and project-relative asset paths.

- **UnityEvent callbacks:** pass `-QueryJson '{"callback":{"ownerName":"Start Button"}}'`. If known, pass the exact `sourceFileID` or add a `method` filter. Follow the returned listener target and owner in the same snapshot. Report ambiguity when multiple matches fit.
- **Prefab sources:** pass `-QueryJson '{"prefabSources":{}}' -ResolveReferences`. Use `instanceFileID` or `guid` to narrow the edges. Keep the instance and source-reference fileIDs distinct. For a nested source, query the resolved prefab at the same snapshot and reuse verified edges when asked for the chain.
- **Other inspection:** request only needed fileIDs, field paths, or projections. Use `-ResolveReferences` only when an external asset path matters. Keep GUIDs and fileIDs as evidence.
- **Changes:** use `scripts/invoke-unity-vcs-diff.ps1` for exact asset differences and `scripts/invoke-unity-change-summary.ps1` for an inventory. Auto summary selects project-scoped staged changes when present. Use explicit historical refs for branch review and the returned merge base for follow-up diffs. Static impact is a lower bound and only applies to supported comparisons.
- **Conflicts:** use `scripts/invoke-unity-conflict-context.ps1` to compare Git stages. Context gathering leaves conflicts and Git configuration untouched.

Narrow queries before raising budgets. Missing or incomplete evidence can’t establish absence. If a helper can’t answer, read only the relevant record in the selected file or Git blob. Search by the exact callback method or GameObject name, or use anchored `m_SourcePrefab` or an exact GUID with capped results. Keep context to the matching record and verify its identity. [Saved query syntax, provenance, and limits](references/serialized-analysis-contract.md)

## Live Editor, setup, and benchmarking

- For installation and dependency decisions, read the [CLI and Pipeline compatibility guide](references/cli-compatibility.md). Install or replace dependencies only when requested.
- For an explicitly requested benchmark, read the [benchmark guide](references/benchmark.md). The workflow launcher compares an isolated dry control with a Scene Context worker.
