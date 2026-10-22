# Measure agent token and time savings

The Windows benchmark launcher compares fresh Codex CLI sessions answering the same saved-state questions. Only one condition receives Unity Scene Context; both may search YAML, read C#, run ordinary installed executables, and write temporary analysis scripts. Unity must remain open and idle with the exporter activated. Questions concern saved working-tree bytes, including uncommitted changes, rather than unsaved Inspector state.

## Run a batch

Requires PowerShell 7.6+, Git with an existing HEAD, and an authenticated Codex CLI supporting `exec --json`, `--output-schema`, and the local app-server configuration/skills/account/model protocols. The launcher was developed against Codex CLI 0.163.0. Unsupported isolation or protocol behavior stops preparation rather than silently changing the experiment. Integration names containing dots are currently rejected because this CLI's dotted override syntax cannot address them safely. No extra Python or .NET SDK is required.

Run this explicitly from PowerShell, replacing the installed-skill and project paths:

```powershell
pwsh -NoProfile -File '<installed-skill>/scripts/invoke-unity-context-benchmark.ps1' `
  -UnityProjectRoot 'C:/Projects/MyGame'
```

The default batch selects one eligible question in each of three categories: a scalar field on a nested object's component, a local serialized reference, and a UnityEvent listener. Selection is seeded and repeatable. Ambiguous object/component identities, stripped objects, external references, unsupported syntax, binary assets, and effective prefab inheritance are excluded. Only simple authored facts with literal source evidence qualify. Candidate storage is capped at 1,000 facts per category in sorted asset/field order; this is a convenience sample, not a uniform project sample. Missing categories and asset-level exclusions are recorded; missing categories reduce the batch size without replacement. An empty task set stops preparation.

Three repetitions produce up to 18 sequential worker sessions. Each has a five-minute deadline: allow up to 90 minutes of worker time plus preparation, configuration checks, and grading. The terminal reports each worker's start and outcome. All sessions consume your normal Codex usage. No dollar or subscription-allowance conversion is performed.

The launcher holds a per-user, project-path lock for the whole batch. A second launcher targeting that project refuses to start. This cannot lock out people, other agents, or other programs; avoid using or changing the project during measurement. Never run this simultaneously with another Editor-driving tool.

## Options and repeat runs

| Parameter | Default | Purpose |
| --- | --- | --- |
| `UnityProjectRoot` | Required | Absolute or resolvable project directory with `Assets`, `Packages`, `ProjectSettings` |
| `CodexPath` | `codex` on PATH | Executable or npm `codex.ps1` shim; batch wrappers are unsupported |
| `OutputDirectory` | New directory under `%LOCALAPPDATA%/UnitySceneContext/benchmarks` | Must not exist or be inside the Unity project |
| `ManifestPath` | Generate tasks | Reuse a previous `manifest.json`; selected source hashes and evidence must still match |
| `Seed` | `1` | Seed for new task selection; ignored when replaying a manifest |
| `Repeats` | `3` | Paired repetitions per available task, from 1 to 100 |
| `TimeoutSeconds` | `300` | Per-worker deadline, from 1 to 3,600 seconds |
| `Model` | Resolved Codex default | Identical model for both conditions; supply explicitly if resolution fails |
| `ReasoningEffort` | Resolved Codex default | Identical reasoning setting; must be supported by the chosen model |

For a quick six-session pilot, use `-Repeats 1`. To compare a new skill version against the same project facts:

```powershell
pwsh -NoProfile -File '<installed-skill>/scripts/invoke-unity-context-benchmark.ps1' `
  -UnityProjectRoot 'C:/Projects/MyGame' `
  -ManifestPath 'C:/Benchmarks/previous/manifest.json' `
  -OutputDirectory 'C:/Benchmarks/next' -Repeats 3
```

The launcher records the current revision, dirty status, project hashes, payload hashes, instructions, model settings, and tool versions. It never changes branches, commits, installs dependencies, saves scenes, or restores user files. Git status excludes disposable `Library`, `Temp`, `Logs`, and `obj` paths. Project-content checks hash files under `Assets`, `Packages`, and `ProjectSettings`; instruction files are checked separately. An input or Editor-session change invalidates the affected pair and stops the batch. This detects persistent changes at checkpoints, not modifications that are made and reverted between them.

## Read the results

Open `report.md` for run outcomes, field-level failure details, and links to saved answers and transcripts. Condition totals show known total tokens, cached input, and worker time including failed attempts. `report.json` contains per-run telemetry, answer diagnostics with expected/actual values, and paired statistics. Answer diagnostics remain separate from execution, telemetry, and isolation failures and cannot make an invalid run valid. Cached input is a subset of input tokens, and exposed reasoning output is reported separately without adding it to output again. A missing usage record is reported as missing, never estimated as zero usage. Time covers worker launch through exit; preparation and grading overhead are outside paired worker time and retained in batch timing.

Savings use `100 × (baseline − skill) / baseline`. Negative savings are retained. Only pairs with two correct, valid answers and a completed final input/Editor check contribute to savings statistics; interrupted pairs remain excluded. Skill payload changes also invalidate a pair. Every attempted run remains in completion/correctness counts and known usage totals. Zero baselines have no percentage. Tool-call counts, tool-output byte counts, repeated identical commands, and helper timings where recognizable support investigation. Repeated commands are an observation, not a reliable retry count.

Both conditions receive answer contract version 2, with identical field meanings in the prompt and JSON Schema. Every answer field is a string:

| Field | Meaning |
| --- | --- |
| `taskId` | Task ID supplied in the question |
| `assetPath` | Project-relative saved asset path |
| `objectPath` | Full hierarchy path of the source object |
| `component` | Source component type |
| `fieldPath` | Exact serialized field path |
| `fileID` | **Source component containing the requested field**, not its GameObject, Transform, or reference target |
| `value` | Exact serialized scalar spelling for scalar tasks |
| `targetFileID` | Local reference target or UnityEvent listener target ID |
| `targetObjectPath` | Full hierarchy path of the target object |
| `method` | Exact UnityEvent listener method name |
| `source` | `saved`, indicating saved working-tree bytes |
| `evidence` | Verbatim raw serialized lines for the scalar value, reference target, or listener target and method |

All tasks require the common task identity, source component ID, saved provenance, and evidence. Scalar tasks require `value`; reference tasks require `targetFileID` and `targetObjectPath`; UnityEvent tasks require those target fields and `method`. The output schema requires every key; prompts request empty strings for unused category fields. The grader continues to ignore unused fields, whether absent or populated, to preserve correctness requirements.

The grader collects every applicable failure: `absentField`, `mismatchedValue`, or `missingEvidenceFragment`. Missing required keys or raw evidence are incomplete; wrong identities, provenance, or applicable values are incorrect. If both occur, incorrect takes precedence. Incorrect, incomplete, timed-out, failed, and invalid runs remain visible. With no correct validated pairs, Markdown savings show `N/A — no correct validated pairs`. The oracle uses the existing serialized parser plus literal raw-record verification; it is not independent certification that every parser behavior is correct. The benchmark does not test the complete skill operation surface.

Plugin 4.5.2 records report format version 2, answer contract version 2, and the instruction precedence policy. Changed prompts and precedence constitute a revised benchmark protocol: disclose that difference when comparing future batches with older reports. Historical reports are preserved and are not regraded. Task selection, lookup helpers, skill instructions, and successful-pair savings calculations are unchanged.

Exit codes are `0` for all scheduled runs correct and valid, `1` for an unsuccessful or interrupted batch, and `2` for preparation failure. Partial results are retained. Worker workspaces are retained in the temporary directory identified by `workerRoot` in the report; they can be removed manually after the batch. Credentials are not copied into reports. Transcripts and manifests contain local paths and project facts, so review them before sharing.

## Isolation and interpretation

The launcher disables discovered unrelated skills, configured MCPs/plugins, apps, hooks, memory, browser tools, web search, and delegation for workers. It checks the resulting skill inventory before measurement. Both conditions receive the same relevant repository `AGENTS.md` contents; automatic global/project instruction loading is disabled to keep that input controlled. Benchmark tool restrictions take precedence over conflicting repository tool-selection instructions, including mandatory skill or MCP usage. Repository safety, read-only, and all other applicable instructions remain in force. This policy is recorded in `instructionPrecedencePolicy` and repeated after the repository instructions in both prompts; repository wording alone no longer rejects preparation. The skill condition explicitly invokes the packaged skill and includes instruction-reading overhead in usage.

Workers have a writable scratch directory and bridge transport directory. Authored project inputs are outside their intended writable scope. The baseline is prohibited from reading skill/exporter code, generated context, manifests, and other workers' results. Both workers are prohibited from reading the answer key. Execution events and visible commands are audited for known violations; detected violations invalidate the run.

This is **audited isolation, not an OS-enforced read boundary**. Indirect shell access, obfuscated paths, and undisclosed tool behavior may escape command inspection. User/managed Codex configuration can also affect tool availability; unsupported preflights must fail rather than bypass organizational controls. Authentication is reused for the execution account; running under a different Windows account may require `codex login` there.

Workers run sequentially in fresh sessions with alternating condition order. Pre-existing bridge outputs are prohibited as inputs, but shared operating-system, prompt, and Editor caches are not reset. These are pilot results for selected questions on this machine, not statistical-significance claims or general savings guarantees. Broaden tasks and projects before publishing broad claims.
