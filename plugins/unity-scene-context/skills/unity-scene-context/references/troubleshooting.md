# Troubleshooting

For failures after idle time, run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\get-agent-context-diagnostics.ps1" -UnityProjectRoot "<project-root>" -Probe` before restarting Unity. Without `-Probe`, it only reads readiness and process state. With `-Probe`, it submits one bounded fresh status request (five-second default timeout). The before/after records preserve heartbeat timestamps and process-check errors. An unchanged heartbeat during a short probe is inconclusive; a recent heartbeat is not proof that a request succeeded.

Exporter 3.3.0 rewrites readiness every five seconds of Editor updates and retries failed writes. If status remains unresponsive, click **Tools > Agent Context v3 > Repair Bridge**, then retry one fresh status request. This reattaches polling and attempts a readiness write without touching scenes. Capture the diagnostic output and Agent Context warnings from the Editor log if repair fails. If Unity's menu itself is blocked, this repair cannot run.

Path check: a Unity project root contains `Assets`, `Packages`, and `ProjectSettings`. `$unityProjectRoot\Assets\Editor\AgentContext\` is exporter source; `$unityProjectRoot\Library\AgentContext\` is runtime state. Readiness is always the latter: `$unityProjectRoot\Library\AgentContext\exporter-ready.json`. Use `-AllowLegacyProjectRoot` only when an explicitly supported legacy project has no `Packages` folder.

- Missing `exporter-ready.json`: confirm all four exporter files exist, keep Unity open, then click or focus the Editor and wait for compilation. Do not submit requests until the ready record matches the project, schema, and live Unity process.
- Exporter reported missing but installed: resolve the nested Unity project root, then check all absolute source paths with `Test-Path -LiteralPath`. Do not infer absence from `rg`, `rg --files`, or Git status because the installer intentionally places `Assets/Editor/AgentContext/` in Git's local exclude file.
- Exporter compile errors: inspect Unity's Console or Editor log. The practical API baseline is Unity 2019.4 LTS, but this exporter has only been demonstrated on Unity 6.
- No response: confirm filename/envelope IDs match, schema is `3.0`, and the operation exists. The watcher pauses during compilation/update.
- Session wrapper: use `scripts\invoke-agent-context-session.ps1` for related queries. It sends one fresh `editorStatus`, reuses the token, and permits only one status refresh/retry. A session result has `status`, `queries`, aggregate `timings`, and `errors`; it does not require manually copying a token.
- PowerShell blocks the helper: launch it with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context.ps1" ...`; do not rely on direct `& script.ps1` execution.
- Query JSON is malformed or loses quotes: write the query as UTF-8 with `Set-Content` and pass `-QueryJsonPath`; this is required for strings with spaces, quotes, arrays, or nested objects. See [examples.md](examples.md).
- Stale status: submit a new unique `editorStatus`; cached files never prove a live Editor. For a short burst of related requests, reuse its returned `statusToken` with `-StatusToken` for up to 30 seconds. `-SkipStatusBarrier` is intentionally reported as not runtime-fresh because it does not recheck idle/play-mode state.
- Machine-readable client categories include `status_token_expired`, `status_token_session_mismatch`, `status_token_invalid`, `status_token_operation_mismatch`, `editor_not_idle`, `editor_unavailable`, and `exporter_not_ready`. Live helpers may recover once from identified transient failures; the session wrapper also refreshes token/session freshness problems within that same allowance; malformed queries, unsupported operations, and missing installations are not retried.
- `invalid_asset_root`: correct the explicit root. Do not silently broaden the search.
- `ambiguous_object`: retry with a candidate `globalObjectId` or `indexedPath`.
- `object_not_found`: refresh the scene/prefab index because names and paths can change.
- `indexed_path_invalid`: the indexed path no longer resolves. Rediscover with `findObjects` and prefer the returned `globalObjectId`; an indexed path is a fallback identity, not permanent truth.
- `identity_disagreement`: a request supplied both `globalObjectId` and `indexedPath`, but they resolved to different objects or the path was stale. The exporter preferred the global identity and reported the disagreement; rediscover with `findObjects` before continuing.
- `unsupported_schema`: pull the repository and run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<plugin>\skills\unity-scene-context\scripts\install-project.ps1" -UnityProjectRoot "<unity-project>" -Force`, then let Unity compile. Schema 2.2 and earlier are intentionally rejected.
- `artifact_lock_timeout`: wait for the active export/prune to finish; do not delete the lock file while Unity is processing.
- Prune removed nothing: `maintainArtifacts` requires `maintenance.prune: true`; dry runs intentionally delete nothing.
- Exact `omitted > 0`: if the omitted records are required, narrow the target/projections first and retry at most once; raise `maxResults` only when narrowing cannot answer the request.
- `hasMore: true`: retry at most once only when a focused request exhausted a recoverable budget. Do not repeat unchanged requests or retry permanent ambiguity/projection warnings.
- If Unity is closed, use batch mode. If the project is already open, use the watcher.
- Partial UnityEvent projection: report the warning. UnityEvent extraction depends on internal serialized property names that can differ by Unity version; other context remains usable.
- Ambiguous UnityEvent target path: use the returned `targetIndexedPath` for navigation and report that cross-scene semantic correspondence is uncertain; do not guess or loop.
- `invalid_projection`, `invalid_component_scope`, or `invalid_compare_scope`: correct the request enum values listed in `request-contract.md`.
- `invalid_find_projection`: `findObjects` is identity-only; remove `include` and issue a focused `objectDetails`, `batchObjectDetails`, or `sceneWiringSummary` request.
- `staleCached`: Unity was not proven live/idle. Treat the result as inspection-only and rerun without `-AllowCached` when runtime freshness matters. Live-session exact reuse is separately labeled `cached`. Offline cache lookup uses `artifact-manifest.json` first and scans response files only as a fallback; cached output remains visibly labeled.
- Timing diagnostics: inspect `clientSummaryVersion`, `timings.rootResolutionMs`, `readinessCheckMs`, `statusBarrierMs`, `requestQueueDelayMs`, `unityExecutionMs`, `responseWaitMs`, `responseParseMs`, `cacheLookupMs`, `resultHandlingMs`, `statusTokenAgeSeconds`, and `resultSizes` to separate client, watcher, Unity, and result-handling costs.
- Output metadata reports estimated context tokens before the result is opened. Use projections or lower limits when the estimate is larger than the available context budget.
- `invalid_asset_path`, `invalid_asset_root`, or `invalid_scene_path`: use a path under `Assets/`. `Packages/` and other project folders are intentionally unsupported.

Non-active scenes are loaded additively and closed without saving. If loaded/active/dirty scene state changes, stop and report it; never save scenes to repair exporter behavior.

## Optional CLI diagnostics

Use `get-agent-context-diagnostics.ps1 -UnityProjectRoot "<root>" -IncludeCli` for Pipeline visibility and bounded console counts. Add `-WaitUntilReady` for a bounded readiness wait, `-ReadConsoleErrors` for at most 20 error entries, or `-CommandSearch 'vcs|status'` for focused command discovery. Pipeline remains optional. CLI-ready does not prove exporter-ready; always require fresh exporter status before relying on live context. See [cli-compatibility.md](cli-compatibility.md) for version negotiation, targeting, recovery limits, and output contracts.
