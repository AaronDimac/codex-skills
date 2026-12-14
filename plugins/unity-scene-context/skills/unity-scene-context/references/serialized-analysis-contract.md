# Serialized analysis contract 1.0

The saved helpers share `scripts/unity-serialized-context.psm1` and `assets/serialized/UnitySerializedReader.cs`, loaded through Add-Type in memory on PowerShell 7.6+. No downloads or extra runtimes are required. Editor transport remains schema `3.0`.

Git stdin preserves the supplied bytes exactly, including empty input and authored BOMs, regardless of console encoding. Process startup adds no encoding preamble and restores any temporary console input encoding change before returning or reporting a launch failure.

Working-tree asset inspection requires neither Git nor an open Editor, exporter, Unity CLI, or Pipeline. Index/revision inspection and the diff, change-summary, and conflict helpers require Git and a repository. Missing Unity CLI preserves exact offline analysis; optional CLI attribution is unavailable, and identity churn remains additions/removals. These helpers never install optional dependencies or create exporter runtime state.

If a sandbox denies launching Git during repository discovery, working-tree inspection continues with the file's SHA-256 and no Git blob identity. Index and revision requests still fail. Never substitute current bytes for a requested historical source.

## Queries

The reader preserves 32 hexadecimal characters in a `guid` field as text, including leading zeroes and exponent-like identifiers. The all-zero GUID retains its local or null reference semantics.

Inspection and diff/conflict details accept `-QueryJson` or `-QueryJsonPath`, up to 64 KiB. Fields are case sensitive. `identities` selects fileID strings or objects with `fileID`; `componentClasses` selects authored class names or class IDs; `fieldPaths` selects dotted fields and their children, including serialized indexed listener/override paths returned by inspection. `projections` selects `properties`, `references`, `events`, or `overrides`. Inspection without projections/paths returns discovery only. Query `limits` can narrow MaxGroups, MaxPropertiesPerGroup, MaxValueCharacters, and MaxOutputBytes within command limits.

### Focused asset inspection

For `invoke-unity-asset-context.ps1`, use one focused mode per query. Combine it only with optional `limits`. The source switches and provenance envelope are the same as general inspection.

| Query | Result |
| --- | --- |
| `{"callback":{"ownerName":"Start Button"}}` | Authored listeners on components owned by GameObjects with that exact name. Supply `sourceFileID` to select a component and `method` to filter listeners. An owner name or component fileID is required. Supplied selectors intersect. |
| `{"prefabSources":{}}` | Direct authored `m_SourcePrefab` fields on non-stripped PrefabInstances. Supply `instanceFileID` or `guid` to narrow the edges. Supplied selectors intersect. |
| `{"objectNames":["Player","Camera"]}` | Find explicit non-stripped GameObjects by exact name in file order. Supply 1 to 100 nonempty strings. Repeated input names do not duplicate rows. Distinct objects with the same name remain separate. |

Object rows report the fileID, name and serialized active flag. With an unambiguous local Transform or RectTransform, look for `transformFileID`, `localPosition` (serialized scalar strings), `parentTransformFileID` and the parent's GameObject identity. Only parent ID `"0"` indicates a root. Missing links are unknown. Ambiguous transform ownership suppresses transform data throughout that snapshot. Coverage describes name selection, not the availability of every relationship or effective prefab state. Check omissions before counting individual names.

FileID and name comparisons are exact and GUID comparisons are case-insensitive. The callback result lists the source owner, component fileID, event field, zero-based listener index, method, exact serialized mode and call-state strings, and raw target reference. For static object, int, float, string, and bool modes (2–6), `argument` includes its `kind`, `state`, and `value`. Numeric and bool values preserve the serialized spelling as strings; string values are decoded and include `spelling` when it differs. Object values are references with their own resolution and optional `declaredType`. States `missing`, `null`, and `unsupported` do not establish a value. Dynamic and void listeners have no static argument; an absent `argument` for an unrecognized mode is unknown. An older helper may omit the field entirely. A locally resolved receiver also provides its GameObject owner and script reference when authored. Distinct matching listeners remain separate. Prefab results separate the instance fileID from the raw source prefab fileID and GUID. Repeat the query on the resolved prefab at the same source to verify the next hop. Stripped object references and overrides do not establish a direct source edge.

Focused results have `operation`, `matches`, `totalMatches`, `omissions.matches` and `coverage`. Limits apply after selection and default to 20 matches (`-MaxGroups`) and 4 KiB (`-MaxOutputBytes`). Rows are omitted whole to preserve exact field values. Use those two limits to narrow focused queries. A complete zero-match result covers the selector and snapshot only.

Add `-ResolveReferences` if an answer needs asset paths. It resolves only GUIDs in selected evidence. The same-source metadata checks and offline fallback apply. If the lookup is ambiguous or unavailable, keep the raw ID and GUID and report the gap. An authored edge is not evidence of effective prefab inheritance.

Replace `<skill>` and `<unity-project-root>` with absolute directories. Substitute the asset paths, IDs and Git refs from your project. Run each example independently.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File '<skill>/scripts/invoke-unity-asset-context.ps1' -UnityProjectRoot '<unity-project-root>' -AssetPath Assets/Main.unity -Source Index -QueryJson '{"identities":["114001"],"projections":["events","references"]}'
pwsh -NoProfile -ExecutionPolicy Bypass -File '<skill>/scripts/invoke-unity-vcs-diff.ps1' -UnityProjectRoot '<unity-project-root>' -AssetPath Assets/Settings.asset -Source Revision -FromRef HEAD~1 -ToRef HEAD
pwsh -NoProfile -ExecutionPolicy Bypass -File '<skill>/scripts/invoke-unity-change-summary.ps1' -UnityProjectRoot '<unity-project-root>' -Source Index -MaxFiles 20
pwsh -NoProfile -ExecutionPolicy Bypass -File '<skill>/scripts/invoke-unity-change-summary.ps1' -UnityProjectRoot '<unity-project-root>' -Source Revision -FromRef main -ToRef HEAD -BranchReview -IncludeAffected
pwsh -NoProfile -ExecutionPolicy Bypass -File '<skill>/scripts/invoke-unity-conflict-context.ps1' -UnityProjectRoot '<unity-project-root>' -AssetPath Assets/Main.prefab
```

For a known component ID, put the query in a scratch file to avoid shell quoting problems. This synthetic example selects component `3` in `Assets/Test.unity`; substitute an ID returned by discovery in your project. A GameObject ID selects that record, not all of its components.

```powershell
Set-Content -LiteralPath ./component-query.json -Value '{"identities":["3"],"projections":["events","references"]}'
pwsh -NoProfile -File '<skill>/scripts/invoke-unity-asset-context.ps1' `
  -UnityProjectRoot '<project>' -AssetPath Assets/Test.unity -QueryJsonPath ./component-query.json
```

Query limits only narrow command limits. To retrieve up to 40 fields from the same component, raise the command limit explicitly too:

```powershell
Set-Content -LiteralPath ./fields-query.json -Value '{"identities":["3"],"projections":["properties"],"limits":{"MaxPropertiesPerGroup":40}}'
pwsh -NoProfile -File '<skill>/scripts/invoke-unity-asset-context.ps1' `
  -UnityProjectRoot '<project>' -AssetPath Assets/Test.unity -QueryJsonPath ./fields-query.json `
  -MaxPropertiesPerGroup 40 -MaxOutputBytes 65536
```

Interpret the envelope before deciding the next step:

- `coverage: incomplete` or `success: false`: analysis failed or parsing stopped. Earlier records may be available, but cannot establish that a later object is absent. Read the bounded errors/warnings; correct the source/limit issue or inspect the narrowly selected raw record with ordinary tools. Do not skip malformed records or treat the partial parse as complete.
- `coverage: partial`: parsing succeeded but output omitted groups, properties, or values. Use `omissions` and truncation metadata to narrow identities/fieldPaths first, then raise the relevant command limit if necessary.
- `coverage: complete`, `success: true`, zero matching groups: the selected source was analyzed completely and the query matched no records. Check source/revision, component ID, and filters before concluding absence from that source.

Ordinary tools remain available for narrowly scoped raw-record inspection when a helper cannot answer the question. Keep source/revision provenance explicit; read only the needed record and nearby delimiter context when troubleshooting parsing.

### Trace a saved callback

First identify candidate **event source components** belonging to the requested object/task relationship. The callback target may be elsewhere: inspecting its own events finds outgoing calls, not incoming ones. Prefer focused helper discovery. If bounded discovery cannot locate the source, search only the selected asset/source for the exact serialized method and inspect its enclosing record, then verify the candidate through the helper. A nearby reference or callback is not evidence that it answers the question.

This synthetic example assumes discovery has identified task components `103` and `104` in `Assets/CallbackLeft.unity`. Component `103` has a narration listener before the requested `Relocate` listener; `104` has an unrelated `Emit` listener. Substitute your discovered source IDs and requested method. Run in a scratch directory; the only file written is the query file. The helper path and project root must be absolute. Change `-Source` and supply `-Revision` consistently on every inspection when selecting staged or historical bytes.

<!-- callback-trace-example -->
```powershell
$helper = '<skill>/scripts/invoke-unity-asset-context.ps1'
$project = '<project>'
$assetPath = 'Assets/CallbackLeft.unity'
$sourceIDs = @('103', '104')
$requestedMethod = 'Relocate'
$queryPath = Join-Path (Get-Location).Path 'callback-query.json'
$inspect = {
    param($ids, $paths, $projections)
    $query = @{identities = @($ids)}
    if ($paths) { $query.fieldPaths = @($paths) }
    if ($projections) { $query.projections = @($projections) }
    $query | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $queryPath
    $json = & $helper -UnityProjectRoot $project -AssetPath $assetPath -Source Worktree `
        -QueryJsonPath $queryPath
    $result = $json | ConvertFrom-Json
    if (-not $result.success -or $result.coverage -cne 'complete') {
        throw "Callback trace requires complete successful inspection; coverage=$($result.coverage); errors=$($result.errors -join '; '); omissions=$($result.omissions | ConvertTo-Json -Compress). Narrow the query."
    }
    # ConvertFrom-Json rounds numeric spellings; retain their JSON text locally.
    $raw = [System.Text.Json.JsonDocument]::Parse([string]$json)
    try {
        for ($i = 0; $i -lt $result.groups.Count; $i++) {
            for ($j = 0; $j -lt $result.groups[$i].properties.Count; $j++) {
                $data = $result.groups[$i].properties[$j].data
                $original = $raw.RootElement.GetProperty('groups')[$i].GetProperty('properties')[$j].GetProperty('data')
                if ($data.state -ceq 'scalar' -and -not $data.PSObject.Properties['spelling'] -and
                    $original.GetProperty('value').ValueKind -eq [System.Text.Json.JsonValueKind]::Number) {
                    $data | Add-Member -NotePropertyName spelling -NotePropertyValue ($original.GetProperty('value').GetRawText())
                }
            }
        }
    } finally { $raw.Dispose() }
    return $result
}
$events = & $inspect $sourceIDs @() @('events')
$listeners = @(foreach ($group in $events.groups) {
    foreach ($property in $group.properties) {
        if ($property.data.state -ceq 'event' -and
            $property.data.m_MethodName.value -ceq $requestedMethod) {
            [pscustomobject]@{sourceComponentID = $group.object.fileID
                listenerPath = $property.property; data = $property.data}
        }
    }
})
if ($listeners.Count -ne 1) {
    throw "Expected one relevant $requestedMethod listener; found $($listeners.Count). Refine the relationship scope or report uncertainty."
}
$listener = $listeners[0]
foreach ($field in @('m_MethodName', 'm_Mode', 'm_CallState')) {
    $value = $listener.data.$field
    if ($value.state -cne 'scalar' -or $value.truncated) { throw "Unresolved listener field: $field" }
}
$target = $listener.data.m_Target
if ($target.resolution -cne 'local' -or -not $target.target.owner) {
    throw 'Target owner is unresolved or external; do not infer its name or placement.'
}
$owner = & $inspect @($target.target.owner) @() @('references')
$transforms = @($owner.groups.properties | Where-Object {
    $_.property -cmatch '^m_Component\[\d+\]\.component$' -and
    $_.data.resolution -ceq 'local' -and $_.data.target.classId -in @('4', '224')
})
if ($transforms.Count -ne 1) { throw 'Expected one owner Transform; report unresolved placement.' }
$placement = & $inspect @($transforms[0].data.fileID) @('m_LocalPosition.x', 'm_LocalPosition.y', 'm_LocalPosition.z') @()
$ownerName = & $inspect @($target.target.owner) @('m_Name') @()
$name = @($ownerName.groups.properties)
if ($name.Count -ne 1 -or $placement.groups.properties.Count -ne 3) { throw 'Missing owner name or coordinates.' }
foreach ($property in @($name) + @($placement.groups.properties)) {
    if ($property.data.state -cne 'scalar' -or $property.data.truncated) { throw 'Unresolved or truncated owner name/placement.' }
}
[pscustomobject]@{source = $events.source; listener = $listener
    owner = $owner.groups; ownerName = $name; placement = $placement.groups}
```
<!-- /callback-trace-example -->

Read the event field from the returned `listenerPath` before `.m_PersistentCalls.m_Calls[index]`; the index is evidence for that source only. Read target ID, method, mode and call state from the selected listener's `data`, retaining scalar `spelling` when present for exact representations. The owner reference query supplies the Transform identity without requesting array summaries that omit values; `ownerName` supplies `m_Name`, and placement supplies the three exact coordinate scalars. The example preserves numeric JSON text as local `spelling` metadata on scalar properties so PowerShell JSON conversion cannot discard trailing zeros; it does not change helper output. Follow returned identities, never copied line offsets or assumed listener indices. Repeat the trace independently for the other asset; source and target IDs may differ.

The example refuses incomplete or partial output and non-unique matches. Also check requested values for `missing`, truncation, and unresolved references before answering; narrow or raise the documented limits when needed. A complete zero-match result only covers the selected candidate records, not every event in the asset. Establish complete relevant search coverage before claiming absence. For cross-asset object existence, inspect that identity in the other asset and corroborate its relationship: fileIDs are asset-local and equal names alone do not establish identity. If the relationship remains ambiguous, say so.

## Envelope and values

Responses contain `serializedAnalysisVersion`, `provider`, `operation`, `projectPath`, and `assetPath` once. Source identities contain `kind`, requested `ref`, resolved `revision`, `blobSha`, `sha256`, and `exists`. Snapshots use exact bytes; external references retain GUID/fileID and never borrow historical names from current assets. Local references resolve only within the selected asset. Asset identity plus fileID/classId is the identity key; display names are non-unique.

`coverage` is `complete`, `partial` (output omissions), or `incomplete` (unsupported syntax/input). `success:false` and bounded `errors` describe failed analysis. Parsing warnings never include source lines. Values distinguish `missing`, `null`, empty strings, scalars, references, ordered sequences, mapping summaries, compact events, and prefab overrides. Scalars preserve spelling when different from parsed values. Long values report `truncated:true` and `originalCharacters`. `omissions` counts omitted whole groups, properties, files, and class counts; individual truncation records and omissions.values describe value loss. Mapping values inside arrays expose keys/counts with omittedFieldValues; narrow fieldPaths to retrieve the values.

Defaults: 50 groups, 20 properties/group, 1,000 characters/value, 16,384 UTF-8 output bytes. MaxOutputBytes accepts 2,048 through 1,048,576; whole records are removed to fit, never JSON bytes. Input limits are 64 MiB, depth 64, one million nodes. Parsing stops with incomplete coverage on budget exhaustion, duplicate keys/fileIDs, aliases, unsupported tags, malformed structures, invalid UTF-8, and conflict markers.

Diffs preserve baseline/candidate, cliVersion, totalChanges, counts, groups, opaquePrefabOverrideGroups, truncation, warnings, and errors. Before/after values are structured state records. Object additions/removals retain the absent side. Ordered arrays conservatively describe replacement/insertion/removal/reordering; no safe overlapping element merge is asserted. Listener/override changes use indexed semantic records. Noise tolerance defaults to zero and applies only to authored Transform properties. Unrelated serialization bookkeeping is excluded unless explicitly selected.

Commit summaries aggregate counts and component classes locally and return no property values. They show at most 20 component classes per file and report omittedComponentClasses. Auto prioritizes project-scoped staged changes; unborn repositories and untracked files are supported. Renames include previousPath. Other files remain file-level evidence; meta files include GUID changes and pair status. Focus on a returned path with the diff helper for details.

Conflicts compare exact base/ours/theirs Git-stage blobs, allowing absent stages. One-sided, identical, competing, addition/deletion, and delete/modify facts are grouped by authored identity. Choices describe retaining a side or manually authoring a reviewed combination. CLI eligibility is tool support only, never proof of resolution.

## Optional review evidence

- `-ResolveReferences` adds `referenceTargets` to inspection and diff. Each row has a `guid`, `side` (`source`, `baseline`, or `candidate`), and `status`. `resolved` rows include the project-relative asset `path`. Other statuses are `notFound`, `ambiguous`, `unknown`, `builtIn`, and `package`. The original values retain GUIDs and fileIDs. The helper checks for duplicate GUIDs under `Assets` and `Packages` using metadata from the selected source. The scan is limited to 4,096 files and 8 MiB of metadata. If it cannot establish uniqueness, the status is `unknown`. Live package-cache paths are excluded from revision evidence. This option can be used with `-UnityCliPath`.
- `-BranchReview` requires `-Source Revision`, `-FromRef`, and `-ToRef`. The helper compares the merge base with the specified tip. `branchReview.items` lists prioritized file paths and bounded review reasons such as `unityEvent`, `reference`, `prefabOverride`, and `metaRisk`. These are cues for a focused diff using `fromRevision` and `toRevision`. `branchReview.status` indicates whether CLI evidence is available, partial, or unavailable. Exact file facts remain available when CLI enrichment fails.
- `-IncludeAffected` returns static project-wide impact for explicit Worktree comparisons against HEAD or clean branch reviews ending at HEAD. `affected` reports bounded scene and prefab paths, counts, scan gaps, and `lowerBound: true`. Dynamic references can be absent. `-AssetPaths` filters the file summary while impact still covers the selected project. Unsupported sources return an unavailable status with a reason. Use `-UnityCliPath` to select the CLI for either change-summary feature.
- Optional rows are trimmed before exact file or field evidence when the byte budget is exceeded. `omissions.referenceTargets`, `branchReview.omittedItems`, and `affected.omittedPaths` track those omissions.

CLI contract 5 includes optional GUID lookup, branch summaries, and static impact. Untested releases newer than beta.13 remain eligible for declared-operation probing. Exact help probes establish availability and each response is validated independently. Synthetic comparisons use standalone disposable Git repositories containing the selected snapshots. See [CLI compatibility](cli-compatibility.md).
