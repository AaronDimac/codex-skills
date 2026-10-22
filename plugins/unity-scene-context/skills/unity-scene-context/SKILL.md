---
name: unity-scene-context
description: Inspect saved, staged, and historical Unity scenes, prefabs, and serialized assets on Windows, Linux, or macOS, or query a local Unity Editor (experimental on macOS/Linux). Exclude source-only C# questions and cross-host Editor access.
---

# Unity Scene Context

This skill provides compact semantic context from a local Unity Editor and saved, staged, or historical Unity assets. It never saves or mutates authored scenes, prefabs, or assets. Installation may write the exporter and Unity import metadata; runtime transport and cache data are disposable files under `Library/AgentContext`.

Requires PowerShell **7.6 or newer (Core)**, invoked with `pwsh`. Saved workflows support Windows x64, Linux x64, and macOS ARM64. Project setup and live queries are experimental on macOS/Linux pending native Editor validation; other architectures are unverified. Windows PowerShell 5.1 is unsupported.

Use an existing local Unity CLI when needed; automatic CLI installation is Windows-only. WSL-to-Windows and remote Editor bridges are unsupported. Saved workflows require only access to the selected project bytes and Git when applicable.

Choose the source before querying:

- **Saved asset bytes:** use the serialized helpers. They need no Unity Editor, exporter, Unity CLI, or Pipeline. Working-tree inspection works without Git; staged or historical sources and VCS comparisons require Git.
- **Live Editor state:** use the exporter with the intended local Editor open and activated. Unity CLI and Pipeline are optional; without them, exporter queries still work, while CLI-assisted recovery and Pipeline console/readiness diagnostics are unavailable.

Keep these sources distinct: a live Editor result cannot establish what is saved, staged, or present in history.

## Live Editor preflight

Use the bundled helper for one focused operation:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>/scripts/invoke-agent-context.ps1" -Operation editorStatus -UnityProjectRoot "<project-root>"
```

It resolves the project, checks the four exporter files with literal `Test-Path`, requires a fresh schema `3.0` readiness record and a running Editor, negotiates `editorStatus`, writes a unique atomic request, and returns bounded output metadata. Runtime locations are `$project/Library/AgentContext/Requests`, `Responses`, and `Results`. The old project-root `AgentContext` directory is not read or migrated; leave it untouched.

The project root must contain `Assets`, `Packages`, and `ProjectSettings`. For an explicitly supported legacy project only, pass `-AllowLegacyProjectRoot`; never use that switch to hide an ambiguous root.

If setup is missing, give the user the absolute installer command from `scripts/install-project.ps1` and run it only when installation was requested. Check each source with `Test-Path -LiteralPath`; do not use `rg`, `rg --files`, or Git status for this check because the exporter is intentionally locally excluded.

Use `-QueryJsonPath` for nested JSON and `-TargetJson` when passing an identity returned by discovery. Reuse a returned `statusToken` only within its freshness window. `-AllowCached` explicitly labels results `staleCached`; cached context is never proof of current Editor state.

## Query workflows

After an idle-period connection failure, run `scripts/get-agent-context-diagnostics.ps1 -UnityProjectRoot "<project-root>" -Probe` once before suggesting a restart. It reports readiness, process visibility, heartbeat timestamps, and a bounded fresh status probe. A failed process lookup does not prove Unity is closed; preserve its underlying error. If the exporter is unresponsive, use Unity's **Tools > Agent Context v3 > Repair Bridge**, then rerun one fresh status request. Do not repeatedly submit queries to an unresponsive bridge or reuse tokens from a previous task.

### Token-efficient saved workflows

Saved workflows run without an Editor, exporter, Unity CLI, or Pipeline. Local processes perform YAML parsing, traversal, reference resolution, comparison, and aggregation. Working-tree inspection does not require Git; staged and historical sources, diffs, summaries, and conflict analysis do. Consume compact semantic results. When a helper cannot answer, ordinary tools remain available for narrowly scoped raw-record inspection with explicit source/revision provenance.

- Discover saved `.unity`, `.prefab`, and text-serialized `.asset` data with `scripts/invoke-unity-asset-context.ps1 -UnityProjectRoot "<root>" -AssetPath "Assets/Main.unity"`. Follow up narrowly with `-QueryJson '{"identities":["123"],"fieldPaths":["m_IsActive"]}'` or projections `properties`, `references`, `events`, `overrides`. Use `-Source Index` for staged bytes or `-Source Revision -Revision <ref>` for history, even without a working-tree file.
- Explain focused changes with `scripts/invoke-unity-vcs-diff.ps1` and the project/asset arguments. Default: saved Worktree against HEAD. Use `-Source Index` for staged verification or `-Source Revision -FromRef <ref> -ToRef <ref>` for historical comparisons. Comparison is exact; optional `-NumericTolerance` suppresses only Transform noise and reports counts. Additions/removals preserve the missing side. Unmatched identities carry a churn advisory.
- Summarize a commit candidate with `scripts/invoke-unity-change-summary.ps1 -UnityProjectRoot "<root>"`. Auto selects project-scoped staged changes when present, otherwise saved worktree changes including untracked files. `-AssetPaths` narrows selection. Other files remain file-level facts, including meta pairing and GUID changes. Write commit wording from these facts, without inferring gameplay intent or using a branch summary as staged evidence.
- Diagnose conflicts with `scripts/invoke-unity-conflict-context.ps1 -UnityProjectRoot "<root>"`. No asset path returns a bounded inventory; a path compares base/ours/theirs Git stages. It returns changed/contested facts and choices, never applies them. Ordered sequence edits remain conservative. `mergeEligible` means tool eligibility, not proof of successful resolution. Never resolve, stage, save, or alter merge configuration.

Saved analysis contract `1.0` is separate from unchanged Editor schema `3.0`. Each result identifies selected source/revision/blob/byte hash. Git stdin preserves exact supplied bytes regardless of console encoding. Worktree data excludes unsaved Editor changes. Never substitute live Inspector evidence for saved, staged, or historical bytes. Serialized context reports authored relationships and exact prefab overrides; use the Editor bridge for effective inheritance and runtime types.

Discover compactly, inspect narrowly, consume semantic summaries, and retry only for identified omissions. Defaults: 50 groups, 20 properties/group, 1,000 characters/value, global 16 KiB valid JSON; summaries default to 50 files. Filters apply before budgets. Coverage distinguishes complete analysis, partial output, and incomplete parsing. Input defaults: 64 MiB, depth 64, one million nodes. Unsupported syntax, conflict markers, or exhausted budgets never prove no changes. Narrow a follow-up before raising limits.

For known components, select their fileID rather than the owning GameObject ID. Use `-QueryJsonPath` for `events`/`references` projections; see the [synthetic examples](references/serialized-analysis-contract.md#queries). Query limits only narrow command limits: raise `-MaxPropertiesPerGroup` or `-MaxOutputBytes` on the command when needed. Incomplete parsing cannot prove object absence; partial output calls for a narrower query guided by omissions. Complete successful analysis with zero matches means the selected query matched no records in that source.

For saved callback questions, distinguish the component owning the event from the component receiving the call. A known target's own events do not identify incoming calls. Discover candidate source components within the requested object/task relationship, inspect their `events` projection, and match the requested method exactly; never substitute a nearby callback or choose the first listener. When bounded helper discovery cannot identify the source, a narrowly scoped raw search for the exact method and enclosing record may locate candidates; verify them with the helper. Follow the selected listener's target to its owning GameObject and Transform independently in each asset. Before answering, verify source ID, event field, target ID, method, mode, call state, and provenance. Zero matches require complete relevant search coverage; multiple plausible matches require further relationship inspection or an explicit ambiguity statement. See the [executable callback trace](references/serialized-analysis-contract.md#trace-a-saved-callback).

CLI dependency contract `3` tests beta.9, beta.11, beta.12, and beta.13 and probes declared operations on newer valid releases. Availability does not prove response compatibility: invalid output falls back to exact saved identities. CLI truncations are supplemented from exact snapshots. Comparisons use only disposable Git objects/indexes; refs, permanent objects, authored files, and merge configuration remain unchanged. Terminal installation is opt-in through `install-agent-skill.ps1 -InstallUnityCli`, targeting beta.13. Tested or probe-eligible installations remain unless `-InstallUnityCli -ReplaceUnityCli` explicitly requests replacement. Version 4.3.0 adds portable helpers and filesystem handling while keeping Editor schema `3.0`; rerun `<skill-directory>/scripts/install-project.ps1 -UnityProjectRoot "<project-root>"` to install the exporter update. Differing customized managed files remain protected unless `-Force` is explicitly supplied. Reinstall the portable skill to update its helpers.

The Windows wizard defaults to Recommended Setup with the exporter, CLI and reviewed Pipeline target; Advanced Setup can omit optional components. It updates older vendor/registry installations, keeps healthy current versions, preserves newer/custom dependencies, and requires correction after failed detection. Terminal install/replace flags keep their explicit semantics.

Live exporter queries do not require Unity CLI or Pipeline. When available, live helpers use optional CLI diagnostics after transient bridge failures, with one recovery allowance and a 30-second CLI budget. Without the CLI, recovery remains bridge-only. CLI readiness never replaces fresh exporter status. Timed-out non-status queries are never resubmitted. Diagnostics never install Pipeline. Pipeline adds optional readiness and console diagnostics. When installation is explicitly requested, `scripts/install-project.ps1 -InstallUnityPipeline` can add the latest package to a Unity 6+ project; existing dependencies remain unless `-ReplaceUnityPipeline` is also supplied. An optional `-UnityPipelineVersion` pins an exact version, and `-UnityCliPath` selects the executable. Package failures warn while preserving core setup. Read [references/cli-compatibility.md](references/cli-compatibility.md) for installation effects, version rules, reliability switches, command search, and explicit console diagnostics. Surface returned CLI notifications without automatically running remediation.

An identified blocked Editor reports `editor_blocked_by_dialog` with bounded `statusErrors` and nullable dialog details, skipping readiness waits and bridge retries. Tell the user which dialog needs attention; after they resolve it, make a fresh request through the normal exporter status barrier. A timed-out non-status query keeps `response_timeout` with these diagnostics. Never dismiss a dialog automatically.

Read [references/serialized-analysis-contract.md](references/serialized-analysis-contract.md) for query and response details.

### Single query

Use one direct helper call when only one operation is needed. It performs its own status barrier unless `-StatusToken` is supplied from a deliberately managed caller. Keep `-SkipStatusBarrier` explicit and treat its result as not runtime-fresh.

### Related query session

For discovery followed by inspection or verification, use the session wrapper. It resolves the root once, performs one fresh status barrier, carries the token internally, and returns all sub-results together:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>/scripts/invoke-agent-context-session.ps1" `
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

Do not loop on incomplete results. Retry at most once when exact omissions show that a focused request exhausted a recoverable budget, and narrow the target or projections before raising that budget. Do not retry an unchanged request after ambiguity, unsupported operations, missing targets, permanent projection warnings, or upstream VCS truncation. Report the missing identity and reason. Use a focused serialized query for staged omissions; never substitute live Editor evidence.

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

For an explicitly requested performance benchmark, use the Windows launcher in `scripts/invoke-unity-context-benchmark.ps1`; read [references/benchmark.md](references/benchmark.md) for prerequisites, usage costs, isolation limits, and report interpretation. It runs paired Codex sessions sequentially against saved project facts. Do not launch a benchmark during ordinary inspection or from a benchmark worker.

Do not create, modify, move, rename, save, or delete authored Unity content while gathering context. Do not use batch mode against an already-open project. If the Editor is compiling, updating, playing, or unavailable, report the state and wait for a fresh status response.
