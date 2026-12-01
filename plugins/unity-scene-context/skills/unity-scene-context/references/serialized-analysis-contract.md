# Serialized analysis contract 1.0

The saved helpers share `scripts/unity-serialized-context.psm1` and `assets/serialized/UnitySerializedReader.cs`, loaded through Add-Type in memory on PowerShell 7.6+. No downloads or extra runtimes are required. Editor transport remains schema `3.0`.

Git stdin preserves the supplied bytes exactly, including empty input and authored BOMs, regardless of console encoding. Process startup adds no encoding preamble and restores any temporary console input encoding change before returning or reporting a launch failure.

Working-tree asset inspection requires neither Git nor an open Editor, exporter, Unity CLI, or Pipeline. Index/revision inspection and the diff, change-summary, and conflict helpers require Git and a repository. Missing Unity CLI preserves exact offline analysis; optional CLI attribution is unavailable, and identity churn remains additions/removals. These helpers never install optional dependencies or create exporter runtime state.

## Queries

Inspection and diff/conflict details accept `-QueryJson` or `-QueryJsonPath`, up to 64 KiB. Fields are case sensitive. `identities` selects fileID strings or objects with `fileID`; `componentClasses` selects authored class names or class IDs; `fieldPaths` selects dotted fields and their children, including serialized indexed listener/override paths returned by inspection. `projections` selects `properties`, `references`, `events`, or `overrides`. Inspection without projections/paths returns discovery only. Query `limits` can narrow MaxGroups, MaxPropertiesPerGroup, MaxValueCharacters, and MaxOutputBytes within command limits.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File <skill>/scripts/invoke-unity-asset-context.ps1 -UnityProjectRoot C:/src/Game -AssetPath Assets/Main.unity -Source Index -QueryJson '{"identities":["114001"],"projections":["events","references"]}'
pwsh -NoProfile -ExecutionPolicy Bypass -File <skill>/scripts/invoke-unity-vcs-diff.ps1 -UnityProjectRoot C:/src/Game -AssetPath Assets/Settings.asset -Source Revision -FromRef HEAD~1 -ToRef HEAD
pwsh -NoProfile -ExecutionPolicy Bypass -File <skill>/scripts/invoke-unity-change-summary.ps1 -UnityProjectRoot C:/src/Game -Source Index -MaxFiles 20
pwsh -NoProfile -ExecutionPolicy Bypass -File <skill>/scripts/invoke-unity-change-summary.ps1 -UnityProjectRoot C:/src/Game -Source Revision -FromRef main -ToRef HEAD -BranchReview -IncludeAffected
pwsh -NoProfile -ExecutionPolicy Bypass -File <skill>/scripts/invoke-unity-conflict-context.ps1 -UnityProjectRoot C:/src/Game -AssetPath Assets/Main.prefab
```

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
