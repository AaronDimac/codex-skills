# Live Editor workflow and setup

Live project setup and queries support a local Editor. macOS and Linux setup are experimental. WSL-to-Windows and remote Editor bridges are unsupported.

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

```powershell
pwsh -NoProfile -File '<installed-skill>/scripts/invoke-unity-live-evidence.ps1' `
  -UnityProjectRoot '<absolute-project-path>' -AssetPath 'Assets/Menu.prefab' `
  -ObjectName 'Start Button' -View Callback
```

Use `invoke-unity-live-evidence.ps1` for callback wiring or the immediate prefab source of a named object. It returns compact Editor evidence with the callback identities or the source path and GUID. The GUID is read from the source asset in the same Editor session. Use `-View Callback` for listeners or `-View PrefabSource` for the source asset. With `-View Callback`, add `-LocalFileIds` to request signed fileIDs. The helper checks the container GUID and leaves IDs null for inherited instances, external targets, and identities with insufficient evidence. A fresh `-StatusToken` is optional under the same rules as the underlying helper. When a name matches several objects, use identity discovery and a focused query with the exact indexed path or global ID. [Unity GlobalObjectId reference](https://docs.unity3d.com/6000.0/Documentation/ScriptReference/GlobalObjectId.html)

After an idle-period connection failure, run `scripts/get-agent-context-diagnostics.ps1 -UnityProjectRoot "<project-root>" -Probe` once before suggesting a restart. It reports readiness, process visibility, heartbeat timestamps, and a bounded fresh status probe. A failed process lookup does not prove Unity is closed; preserve its underlying error. If the exporter is unresponsive, use Unity's **Tools > Agent Context v3 > Repair Bridge**, then rerun one fresh status request. Do not repeatedly submit queries to an unresponsive bridge or reuse tokens from a previous task.

Sandbox process visibility can differ from file access. A recent heartbeat alone does not establish responsiveness; use the fresh status probe and its matching session identity.

## Setup and diagnostics

The Windows wizard defaults to Recommended Setup with the exporter, CLI and reviewed Pipeline target; Advanced Setup can omit optional components. It updates older vendor/registry installations, keeps healthy current versions, preserves newer/custom dependencies, and requires correction after failed detection. Terminal install/replace flags keep their explicit semantics.

Live exporter queries do not require Unity CLI or Pipeline. When available, live helpers use optional CLI diagnostics after transient bridge failures, with one recovery allowance and a 30-second CLI budget. Without the CLI, recovery remains bridge-only. CLI readiness never replaces fresh exporter status. Timed-out non-status queries are never resubmitted. Diagnostics never install Pipeline. Pipeline adds optional readiness and console diagnostics. When installation is explicitly requested, `scripts/install-project.ps1 -InstallUnityPipeline` can add the latest package to a Unity 6+ project; existing dependencies remain unless `-ReplaceUnityPipeline` is also supplied. An optional `-UnityPipelineVersion` pins an exact version, and `-UnityCliPath` selects the executable. The installer uses `--no-skill` where supported to suppress companion agent-skill updates. Package failures warn while preserving core setup. Read [references/cli-compatibility.md](cli-compatibility.md) for installation effects, version rules, reliability switches, command search, and explicit console diagnostics. Surface returned CLI notifications without automatically running remediation.

An identified blocked Editor reports `editor_blocked_by_dialog` with bounded `statusErrors` and nullable dialog details, skipping readiness waits and bridge retries. Tell the user which dialog needs attention; after they resolve it, make a fresh request through the normal exporter status barrier. A timed-out non-status query keeps `response_timeout` with these diagnostics. Never dismiss a dialog automatically.

## Query patterns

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

The wrapper accepts a bounded JSON array of entries with `operation`, `query` or `queryFile`, `target` or `targetFile`, `limits` or `limitsFile`, and optional `timeoutSeconds`. The wrapper renews an expired status token before dispatch, including with CLI recovery disabled. Do not retry malformed queries, unsupported operations, or missing exporter installations.

Pass `-BatchInspectorQueries` to combine adjacent scene `objectDetails` entries with matching projections, filters, limits and timeouts. The session returns one `batchObjectDetails` summary per combined group. Read `objects` in input order and check each record's `errorCode` before using `details`. Omit the switch when you need one summary per input.

Live results are temporary. Pass `-KeepArtifacts` for an inspection you need later. See [retention and cleanup](request-contract.md#explicit-maintenance).

Submit the smallest focused operation. Read the response and only the exact absolute `outputPaths` it names. Search large JSONL results with a bounded filter. If the Editor is unavailable, use the [saved helpers](serialized-analysis-contract.md) and label the source in your answer.

For wiring, use two steps: `findObjects` is identity-only; pass its `globalObjectId` or `indexedPath` to `objectDetails` with `events`, `references`, or projections. For several known targets, use `batchObjectDetails`; for a bounded component-driven wiring report, use `sceneWiringSummary`.

Prefer `events:summary` or `sceneWiringSummary` for UnityEvent questions. Their compact listener records identify the source component/event and the target object path, component type/ordinal, method, mode, and meaningful static argument without exposing UnityEvent serialization internals. For a known object in two scenes or prefabs, use focused `compareObjects` with only the required projections before considering `compareScenes`; event comparisons return one bounded difference per listener.

Do not loop on incomplete results. Retry at most once when exact omissions show that a focused request exhausted a recoverable budget, and narrow the target or projections before raising that budget. Do not retry an unchanged request after ambiguity, unsupported operations, missing targets, permanent projection warnings, or upstream VCS truncation. Report the missing identity and reason. Use a focused serialized query for staged omissions; never substitute live Editor evidence.

Read [references/request-contract.md](request-contract.md) before manual envelope creation. Read [references/examples.md](examples.md) for operations and [references/troubleshooting.md](troubleshooting.md) only when preflight or readiness fails. Manual envelopes are for debugging or unsupported complex cases; schema `2.x` requests must be replaced with schema `3.0` requests after reinstalling the exporter.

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

Do not create, modify, move, rename, save, or delete authored Unity content while gathering context. Do not use batch mode against an already-open project. If the Editor is compiling, updating, playing, or unavailable, report the state and wait for a fresh status response.
