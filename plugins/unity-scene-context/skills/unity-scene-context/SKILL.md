---
name: unity-scene-context
description: Inspect saved, staged, and historical Unity scenes, prefabs, and serialized assets on Windows, Linux, or macOS, or query a local Unity Editor (experimental on macOS/Linux). Exclude source-only C# questions and cross-host Editor access.
---

# Unity Scene Context

Use PowerShell **7.6+** (`pwsh`). Keep saved, staged, historical, and live Editor evidence distinct. Work read-only when gathering context. Saved inspection supports Windows x64, Linux x64, and macOS ARM64 without Unity Editor, Pipeline, or the exporter. Working-tree inspection works without Git. Staged, historical, and VCS queries require Git.

## Saved workflows

Start with `scripts/invoke-unity-asset-context.ps1 -UnityProjectRoot "<root>" -AssetPath "<asset>"`. The default reads the working tree. Pass `-Source Index` for staged bytes or `-Source Revision -Revision <ref>` for history. Use absolute project roots and project-relative asset paths.

- **UnityEvent callbacks:** pass `-QueryJson '{"callback":{"ownerName":"Start Button"}}'`. If known, pass the exact `sourceFileID` or add a `method` filter. Follow the returned listener target and owner in the same snapshot. Report ambiguity when multiple matches fit.
- **Prefab sources:** pass `-QueryJson '{"prefabSources":{}}' -ResolveReferences`. Use `instanceFileID` or `guid` to narrow the edges. Keep the instance and source-reference fileIDs distinct. For a nested source, query the resolved prefab at the same snapshot and reuse verified edges when asked for the chain.
- **Other inspection:** request only needed fileIDs, field paths, or projections. Use `-ResolveReferences` only when an external asset path matters. Keep GUIDs and fileIDs as evidence.
- **Changes:** use `scripts/invoke-unity-vcs-diff.ps1` for exact asset differences and `scripts/invoke-unity-change-summary.ps1` for an inventory. Auto summary selects project-scoped staged changes when present. Use explicit historical refs for branch review and the returned merge base for follow-up diffs. Static impact is a lower bound and only applies to supported comparisons.
- **Conflicts:** use `scripts/invoke-unity-conflict-context.ps1` to compare Git stages. Context gathering leaves conflicts and Git configuration untouched.

Narrow queries before raising budgets. Missing or incomplete evidence can’t establish absence. If a helper can’t answer, read only the relevant record in the selected file or Git blob. Search by the exact callback method or GameObject name, or use anchored `m_SourcePrefab` or an exact GUID with capped results. Keep context to the matching record and verify its identity. [Saved query syntax, provenance, and limits](references/serialized-analysis-contract.md)

## Live Editor, setup, and benchmarking

- For live state, read the [Editor workflow](references/live-editor-workflow.md) and start with a fresh exporter status check. Live queries on macOS/Linux are experimental. The bridge requires a local Editor and exporter. Keep authored files untouched.
- For installation and dependency decisions, read the [CLI and Pipeline compatibility guide](references/cli-compatibility.md). Install or replace dependencies only when requested.
- For an explicitly requested benchmark, read the [benchmark guide](references/benchmark.md). The saved workflow launcher uses an isolated dry control and a skill treatment.
