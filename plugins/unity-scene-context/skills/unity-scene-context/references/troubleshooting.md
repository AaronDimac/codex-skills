# Troubleshooting

- No response: confirm filename/envelope IDs match, schema is `2.0`, and the operation exists. The watcher pauses during compilation/update.
- Stale status: submit a new unique `editorStatus`; cached files never prove a live Editor.
- `invalid_asset_root`: correct the explicit root. Do not silently broaden the search.
- `ambiguous_object`: retry with a candidate `globalObjectId` or `indexedPath`.
- `object_not_found`: refresh the scene/prefab index because names and paths can change.
- `unsupported_schema`: rewrite for v2; there is no v1 compatibility.
- Exact `omitted > 0`: raise `maxResults` only if needed.
- `hasMore: true`: raise the relevant global budget and retry the focused request.
- If Unity is closed, use batch mode. If the project is already open, use the watcher.

Non-active scenes are loaded additively and closed without saving. If loaded/active/dirty scene state changes, stop and report it; never save scenes to repair exporter behavior.
