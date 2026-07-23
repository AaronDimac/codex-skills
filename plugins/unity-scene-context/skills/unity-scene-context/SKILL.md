---
name: unity-scene-context
description: Use on native Windows when local Unity Editor context from authored scenes, prefabs, Inspector data, UnityEvents, references, or serialized assets is required. Exclude source-only C# questions, WSL, cloud agents, and remote Editors that are not locally accessible.
---

# Unity Scene Context

This skill is a read-only query bridge to a local Unity Editor. It never saves or mutates authored scenes, prefabs, or assets. Installation may write the exporter and Unity import metadata; runtime transport and cache data are disposable files under `Library/AgentContext`.

## Deterministic preflight

Use the bundled helper for normal work:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context.ps1" -Operation editorStatus -UnityProjectRoot "<project-root>"
```

It resolves the project, checks the four exporter files with literal `Test-Path`, requires a fresh schema `3.0` readiness record and a running Editor, negotiates `editorStatus`, writes a unique atomic request, and returns bounded output metadata. Runtime locations are `$project\Library\AgentContext\Requests`, `Responses`, and `Results`. The old project-root `AgentContext` directory is not read or migrated; leave it untouched.

If setup is missing, give the user the absolute installer command from `scripts\install-project.ps1` and run it only when installation was requested. Check each source with `Test-Path -LiteralPath`; do not use `rg`, `rg --files`, or Git status for this check because the exporter is intentionally locally excluded.

Use `-QueryJsonPath` for nested JSON and `-TargetJson` when passing an identity returned by discovery. Reuse a returned `statusToken` only within its freshness window. `-AllowCached` explicitly labels results `staleCached`; cached context is never proof of current Editor state.

## Query workflow

Search compact indexes under `Library/AgentContext/Results` first, then submit the smallest focused operation. Read the response and only the exact absolute `outputPaths` it names. Never open large JSONL files wholesale or inspect Unity YAML unless explicitly requested.

For wiring, use two steps: `findObjects` is identity-only; pass its `globalObjectId` or `indexedPath` to `objectDetails` with `events`, `references`, or projections. For a bounded multi-object wiring report, use `sceneWiringSummary`.

Read [references/request-contract.md](references/request-contract.md) before manual envelope creation. Read [references/examples.md](references/examples.md) for operations and [references/troubleshooting.md](references/troubleshooting.md) only when preflight or readiness fails. Manual envelopes are for debugging or unsupported complex cases; schema `2.x` requests must be replaced with schema `3.0` requests after reinstalling the exporter.

Supported operations include `editorStatus`, `refreshAssets`, `sceneIndex`, `findObjects`, `assetIndex`, `objectDetails`, `batchObjectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`, `referenceSearch`, `compareObjects`, `descendantComponents`, `sceneWiringSummary`, and explicitly requested `maintainArtifacts` pruning.

Keep all query paths under `Assets/`; never broaden an invalid root. Treat display names as non-unique, prefer stable object identities, bound result and serialization limits, and report omissions or projection warnings.

## Safety boundary

Do not create, modify, move, rename, save, or delete authored Unity content while gathering context. Do not use batch mode against an already-open project. If the Editor is compiling, updating, playing, or unavailable, report the state and wait for a fresh status response.
