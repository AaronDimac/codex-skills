---
name: unity-scene-context
description: Use on native Windows when local Unity Editor context from authored scenes, prefabs, Inspector data, UnityEvents, references, or serialized assets is required. Exclude source-only C# questions, WSL, cloud agents, and remote Editors that are not locally accessible.
---

# Unity Scene Context

This skill is a read-only query bridge to a local Unity Editor plus a bounded analyzer for saved working-tree and staged-index scene and prefab changes. It never saves or mutates authored scenes, prefabs, or assets. Installation may write the exporter and Unity import metadata; runtime transport and cache data are disposable files under `Library/AgentContext`.

## Deterministic preflight

Use the bundled helper for one focused operation:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context.ps1" -Operation editorStatus -UnityProjectRoot "<project-root>"
```

It resolves the project, checks the four exporter files with literal `Test-Path`, requires a fresh schema `3.0` readiness record and a running Editor, negotiates `editorStatus`, writes a unique atomic request, and returns bounded output metadata. Runtime locations are `$project\Library\AgentContext\Requests`, `Responses`, and `Results`. The old project-root `AgentContext` directory is not read or migrated; leave it untouched.

The project root must contain `Assets`, `Packages`, and `ProjectSettings`. For an explicitly supported legacy project only, pass `-AllowLegacyProjectRoot`; never use that switch to hide an ambiguous root.

If setup is missing, give the user the absolute installer command from `scripts\install-project.ps1` and run it only when installation was requested. Check each source with `Test-Path -LiteralPath`; do not use `rg`, `rg --files`, or Git status for this check because the exporter is intentionally locally excluded.

Use `-QueryJsonPath` for nested JSON and `-TargetJson` when passing an identity returned by discovery. Reuse a returned `statusToken` only within its freshness window. `-AllowCached` explicitly labels results `staleCached`; cached context is never proof of current Editor state.

## Query workflows

After an idle-period connection failure, run `scripts\get-agent-context-diagnostics.ps1 -UnityProjectRoot "<project-root>" -Probe` once before suggesting a restart. It reports readiness, process visibility, heartbeat timestamps, and a bounded fresh status probe. A failed process lookup does not prove Unity is closed; preserve its underlying error. If the exporter is unresponsive, use Unity's **Tools > Agent Context v3 > Repair Bridge**, then rerun one fresh status request. Do not repeatedly submit queries to an unresponsive bridge or reuse tokens from a previous task.

### Saved VCS changes

For “what changed in this scene/prefab,” require one sensible explicit `.unity` or `.prefab` path and run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-unity-vcs-diff.ps1" -UnityProjectRoot "<project-root>" -AssetPath "Assets/Game/Scenes/Main.unity"
```

The default candidate is the working tree. For deterministic staged verification, add `-Source Index`. Index mode copies the Git index and creates an unreferenced comparison commit in a temporary object database; it does not create a ref or modify the repository index, worktree, history, or permanent objects. Use `-IncludeImpactSummary` only when a conservative touched-category summary is useful.

Absolute asset paths and project-relative paths are accepted. Ask for the project and asset paths when either is missing or ambiguous; never scan the entire project automatically. V1 semantic VCS analysis supports only `.unity` and `.prefab`. For `.asset`, `.meta`, ProjectSettings YAML, or other files, report that semantic analysis is unavailable; do not fall back automatically to raw `git diff`.

The helper requires exactly Unity CLI `1.0.0-beta.9` and emits only compact normalized JSON. Never pass the full Unity CLI JSON response to the model. Unity CLI beta.9 reports prefab-instance `m_Modification` values as truncated aggregates, so treat records marked `opaquePrefabOverride` as incomplete and never infer their hidden properties. Installation and replacement are opt-in through `scripts\install-agent-skill.ps1 -InstallUnityCli`; without that switch, installation reports a missing or mismatched CLI but leaves Editor-backed scene-context queries usable.

VCS provenance is saved working-tree or staged-index state against `HEAD`; it is separate from Editor result provenance (`live`, `cached`, or `staleCached`). A VCS diff does not include unsaved Editor changes. State the selected candidate and this distinction whenever the open scene may be dirty.

### Single query

Use one direct helper call when only one operation is needed. It performs its own status barrier unless `-StatusToken` is supplied from a deliberately managed caller. Keep `-SkipStatusBarrier` explicit and treat its result as not runtime-fresh.

### Related query session

For discovery followed by inspection or verification, use the session wrapper. It resolves the root once, performs one fresh status barrier, carries the token internally, and returns all sub-results together:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context-session.ps1" `
    -UnityProjectRoot "<unity-project-root>" -QueriesJsonPath "<session-queries.json>" -FinalStatusCheck
```

The session sequence should normally be:

```text
editorStatus → findObjects → batchObjectDetails or sceneWiringSummary → optional final editorStatus
```

The wrapper accepts a bounded JSON array of entries with `operation`, `query` or `queryFile`, `target` or `targetFile`, `limits` or `limitsFile`, and optional `timeoutSeconds`. It performs at most one bounded status refresh/retry when a token expires. Do not retry malformed queries, unsupported operations, or missing exporter installations.

Search compact indexes under `Library/AgentContext/Results` first, then submit the smallest focused operation. Read the response and only the exact absolute `outputPaths` it names. Never open large JSONL files wholesale or inspect Unity YAML unless explicitly requested.

For wiring, use two steps: `findObjects` is identity-only; pass its `globalObjectId` or `indexedPath` to `objectDetails` with `events`, `references`, or projections. For several known targets, use `batchObjectDetails`; for a bounded component-driven wiring report, use `sceneWiringSummary`.

Prefer `events:summary` or `sceneWiringSummary` for UnityEvent questions. Their compact listener records identify the source component/event and the target object path, component type/ordinal, method, mode, and meaningful static argument without exposing UnityEvent serialization internals. For a known object in two scenes or prefabs, use focused `compareObjects` with only the required projections before considering `compareScenes`; event comparisons return one bounded difference per listener.

Do not loop on incomplete results. Retry at most once when exact omissions show that a focused request exhausted a recoverable budget, and narrow the target or projections before raising that budget. Do not retry an unchanged request after ambiguity, unsupported operations, missing targets, permanent projection warnings, or upstream VCS truncation. Report the missing identity and reason. Never use raw Unity YAML or live Editor state to fill a staged-index gap unless the user explicitly requests a separate inspection and accepts the different provenance.

Read [references/request-contract.md](references/request-contract.md) before manual envelope creation. Read [references/examples.md](references/examples.md) for operations and [references/troubleshooting.md](references/troubleshooting.md) only when preflight or readiness fails. Manual envelopes are for debugging or unsupported complex cases; schema `2.x` requests must be replaced with schema `3.0` requests after reinstalling the exporter.

Supported operations include `editorStatus`, `refreshAssets`, `sceneIndex`, `findObjects`, `assetIndex`, `objectDetails`, `batchObjectDetails`, `assetDetails`, `prefabQuery`, `prefabDetails`, `referenceSearch`, `compareObjects`, `compareScenes`, `descendantComponents`, `sceneWiringSummary`, and explicitly requested `maintainArtifacts` pruning. Use `compareScenes` with explicit `leftScenePath` and `rightScenePath` for two complete saved scene assets.

Keep all query paths under `Assets/`; never broaden an invalid root. Treat display names as non-unique, prefer stable object identities, bound result and serialization limits, and report omissions or projection warnings.

Avoid these anti-patterns:

- Calling `editorStatus` before every related query.
- Calling `objectDetails` repeatedly when `batchObjectDetails` applies.
- Using display names as follow-up identities.
- Treating cached indexes as current Editor state.
- Using `-AllowCached` when runtime freshness matters.
- Using `-SkipStatusBarrier` for validation that depends on Editor idle state.

Every session and one-shot summary includes `clientSummaryVersion: "1"`, provenance, status-token age, exact response-provided `outputPaths`, result sizes, and timing fields for root resolution, readiness, status barrier, queue delay, Unity/exporter execution, response wait/parse, cache lookup, and result handling. `staleCached` is inspection-only and never proves current Editor state.

## Safety boundary

Do not create, modify, move, rename, save, or delete authored Unity content while gathering context. Do not use batch mode against an already-open project. If the Editor is compiling, updating, playing, or unavailable, report the state and wait for a fresh status response.
