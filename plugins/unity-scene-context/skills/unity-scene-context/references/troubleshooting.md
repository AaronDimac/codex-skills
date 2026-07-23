# Troubleshooting

Path check: `$unityProjectRoot\Assets\Editor\AgentContext\` is exporter source; `$unityProjectRoot\Library\AgentContext\` is runtime state. Readiness is always the latter: `$unityProjectRoot\Library\AgentContext\exporter-ready.json`.

- Missing `exporter-ready.json`: confirm all four exporter files exist, keep Unity open, then click or focus the Editor and wait for compilation. Do not submit requests until the ready record matches the project, schema, and live Unity process.
- Exporter reported missing but installed: resolve the nested Unity project root, then check all absolute source paths with `Test-Path -LiteralPath`. Do not infer absence from `rg`, `rg --files`, or Git status because the installer intentionally places `Assets/Editor/AgentContext/` in Git's local exclude file.
- Exporter compile errors: inspect Unity's Console or Editor log. The practical API baseline is Unity 2019.4 LTS, but this exporter has only been demonstrated on Unity 6.
- No response: confirm filename/envelope IDs match, schema is `3.0`, and the operation exists. The watcher pauses during compilation/update.
- PowerShell blocks the helper: launch it with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<skill-directory>\scripts\invoke-agent-context.ps1" ...`; do not rely on direct `& script.ps1` execution.
- Query JSON is malformed or loses quotes: write the query as UTF-8 with `Set-Content` and pass `-QueryJsonPath`; this is required for strings with spaces, quotes, arrays, or nested objects. See [examples.md](examples.md).
- Stale status: submit a new unique `editorStatus`; cached files never prove a live Editor. For a short burst of related requests, reuse its returned `statusToken` with `-StatusToken` for up to 30 seconds. `-SkipStatusBarrier` is intentionally reported as not runtime-fresh because it does not recheck idle/play-mode state.
- `invalid_asset_root`: correct the explicit root. Do not silently broaden the search.
- `ambiguous_object`: retry with a candidate `globalObjectId` or `indexedPath`.
- `object_not_found`: refresh the scene/prefab index because names and paths can change.
- `unsupported_schema`: pull the repository and run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<plugin>\skills\unity-scene-context\scripts\install-project.ps1" -UnityProjectRoot "<unity-project>" -Force`, then let Unity compile. Schema 2.2 and earlier are intentionally rejected.
- `artifact_lock_timeout`: wait for the active export/prune to finish; do not delete the lock file while Unity is processing.
- Prune removed nothing: `maintainArtifacts` requires `maintenance.prune: true`; dry runs intentionally delete nothing.
- Exact `omitted > 0`: raise `maxResults` only if needed.
- `hasMore: true`: raise the relevant global budget and retry the focused request.
- If Unity is closed, use batch mode. If the project is already open, use the watcher.
- Partial UnityEvent projection: report the warning. UnityEvent extraction depends on internal serialized property names that can differ by Unity version; other context remains usable.
- `invalid_projection`, `invalid_component_scope`, or `invalid_compare_scope`: correct the request enum values listed in `request-contract.md`.
- `invalid_find_projection`: `findObjects` is identity-only; remove `include` and issue a focused `objectDetails`, `batchObjectDetails`, or `sceneWiringSummary` request.
- `staleCached`: Unity was not proven live/idle. Treat the result as inspection-only and rerun without `-AllowCached` when runtime freshness matters. Live-session exact reuse is separately labeled `cached`.
- Output metadata reports estimated context tokens before the result is opened. Use projections or lower limits when the estimate is larger than the available context budget.
- `invalid_asset_path`, `invalid_asset_root`, or `invalid_scene_path`: use a path under `Assets/`. `Packages/` and other project folders are intentionally unsupported.

Non-active scenes are loaded additively and closed without saving. If loaded/active/dirty scene state changes, stop and report it; never save scenes to repair exporter behavior.
