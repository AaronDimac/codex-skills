# Three-arm Unity lab

Read the [project comparison](project-results.md), [synthetic campaign](results.md) and [dependency review](release-review.md) for measured behavior and limitations.

Use this Windows development harness to measure independent Codex CLI runs. The [published skill](../../plugins/unity-scene-context/README.md) does not install it. The fixture is generated from scratch. Never place the lab in a user project. Codex receives task prompts and tool results through the signed-in ChatGPT service.

## Verify saved files locally

For private Unity projects, use the separate offline check. It runs Git and the PowerShell saved-asset helper locally and never invokes Codex, Unity CLI, an Editor or an MCP server. Run from this checkout. Replace the project root and scene names with your own. Use a new private output path outside the tested Git repository.

```powershell
python -B tools/scene-bench/check_saved.py '<unity-project-root>' 'AgentContext/saved-check.json' 'Assets/Main.unity' 'Assets/Development.unity' --sample
```

The independent reader counts Unity document classes and checks a bounded sample of IDs, flags and inline references against the helper. It also verifies SHA-256 hashes and compares HEAD, status and both Git diffs before and after the run. With `--sample`, it adds the two most recent revisions touching each named file and the smallest, middle and largest text prefabs and assets up to 4 MiB. The private JSON includes project paths, revisions and individual checks. Keep that file local. Passing these checks does not measure model accuracy or token consumption.

## Prepare the synthetic model benchmark

Use Python 3.11+, Git, PowerShell Core 7.6+, Unity 6000.0.67f1, the official Windows CLI 1.3.0, and the same standalone Codex CLI (tested with 0.177.1) throughout. The runner requires local file-backed ChatGPT authentication on the same volume as the home directory. It links the login file temporarily in a private Codex home, without including it in results. Check `codex login status` and verify `gpt-6-luna` and medium in `codex debug models`. Do not use an API key.

Run in PowerShell from the repository root. Set `$editor` to your installed Editor executable and `$unity` to a verified standalone Unity CLI executable. Its directory should contain no other executables. Use a new directory for each lab.

```powershell
$lab = (New-Item -ItemType Directory -Path "$env:TEMP/scene-lab-$([guid]::NewGuid())").FullName
$editor = '<absolute-path-to-Unity.exe>'
$unity = (Get-Command unity.exe).Source
python -B tools/scene-bench/test_bench.py
./tools/scene-bench/start.ps1 -Lab $lab -Editor $editor
```

The generator builds two scenes and two prefabs, commits two revisions in the new fixture only, and opens Trial with an unsaved change. Wait for `Game/Library/AgentContext/exporter-ready.json` to report idle. Confirm the CLI version and current Editor path. Keep this Editor dedicated to the run. A restart changes the identity and requires a new campaign. Do not save Trial.

## Measure

Use one CLI build per comparison. The project study used Codex CLI 0.177.3. For a separate authorized project, pass `--suite <private-json>` and point `--project` at the disposable Unity folder. If its Git root has an AGENTS.md, review that file first and pass the lowercase SHA-256 as `--instructions-sha256`. Nested configuration and additional inherited instructions are rejected along the path to the Git root. Keep the prompts, keys, setup scripts, logs and project-specific manifests outside the clone.

Arm B registers only the official server. The [inspection allowlist](isolate.py) excludes write, capture, play and code execution tools. Confirm the CLI reports the expected enabled tools and project. Treat any unexpected mutation as an invalid campaign. Stop, check the clone and original independently, and start a new output folder after restoring the fixture. Never point this experiment at a user's active Editor. Prompt restrictions alone failed in an earlier run.

```powershell
$out = 'AgentContext/scene-lab-v1'
python -B tools/scene-bench/inventory.py $unity "$lab/Game"
if ($LASTEXITCODE) { throw 'Check the Unity MCP tool list before continuing.' }
$params = @('-B','tools/scene-bench/run.py','--project',"$lab/Game",'--unity',$unity,'--out',$out,'--budget','2400000')
python @params --phase pilot
```

Review all three `pilot-1-*/result.json` files and the command and MCP events under `0/events.jsonl`. A should see no Unity command, skill or server. B should have just the official Unity server and demonstrate a live query of Trial. C should find Unity and the local skill and get a fresh response via its bridge. Check the shell's Git access in the history task. Reject unrelated tools, project mutations and answers derived from generator code. Only after successful review record the decision and start the main phase.

```powershell
Set-Content "$out/pilots-reviewed" 'Reviewed all three traces and verified live identity and counters'
python @params --phase main
python @params --phase main --tasks scene --repeat 2
python @params --phase holdout
python -B tools/scene-bench/report.py $out
```

Use `--arms AC`, `--category prefab`, `--tasks trace history`, `--max-runs 3` or `--timeout 180` for subsets. Repetitions count from one and completed runs are skipped. The soft token budget counts completed conversations across phases and is checked before the next conversation. A call can exceed it. A failed process, missing telemetry or drift stops the run. Preserve incomplete directories outside the output folder before retrying a failed conversation. Account separately for their cost. Never run two campaigns on the same Editor simultaneously. For a new implementation use a new output directory and compare reports with `report.py first second`.

## Interpret

Task IDs must be unique ignoring case. The runner reserves `pilot` in every capitalization for preflight runs.

For custom suites, set `holdout: true` for transfer questions and `capability: true` for live-only questions. Reports separate held-out tasks first, then multi-turn sessions, then live-only questions. These groups stay outside the common comparison even when they share a workflow label. The CSV keeps each original category.

Resume and control reuse require matching Git index entries across the repository, including staged changes outside a nested Unity folder. The manifest also fingerprints the runner, isolation, metrics and reporting modules. Use a new output directory after changing any of them. Older campaigns without these fingerprints can still be summarized individually.

Resuming a campaign also requires the same relative skill file paths and contents. Moving the entire skill directory preserves its fingerprint. Before each C session, the runner checks the installed copy against the campaign manifest. If a helper changes during the campaign, the runner stops before launching the next C session. Restore the original skill to resume or use a new output directory for the changed skill.

To retest a changed skill, complete the pilots again in a new folder. Use `--arms C` for matched retests. Run `python -B tools/scene-bench/report.py --reuse-controls first second` to create `paired.json` and `reused-controls.json` in the second folder. Complete new triplets take precedence. The tool refuses mismatched environments and partial controls. Each folder's CSV contains only actual attempts, with answers omitted. Inspect task IDs and timestamps before sharing. A null expected answer suppresses the format suffix and requires a separate manual rubric. Keep these qualitative reviews out of automatic exact-match aggregates.

The [task file](tasks.json) holds questions, ordered answer keys and a separate validation split. Only the question and common formatting instruction go to the worker. The values come from [fixture construction](BuildLab.cs), [history creation](start.ps1) and [live setup](OpenLab.cs). Exact ordered field equality after trimming whitespace determines success. Extra fields reduce partial credit. A correct admission of unavailable live state can still fail full coverage. Inspect such responses separately. Retained sessions replay the same two questions with an explicit thread ID. Compare them with the standalone hierarchy and prefab tasks.

The report sums input and output once, verifies the final cumulative session counter and subtracts previous turns. Cached input and reasoning are subsets. Bytes describe emitted shell text or reserialized MCP results. Failures include nonzero search exits. Private raw events, answers, timestamps, setup times, effective settings and per-turn usage stay under the ignored output directory. Keep those files local. The report requires complete triplets and refuses invalid or unfinished attempts. Use a generic disposable fixture with its own suite via `--suite` only when its data is authorized for the model service.

The sandbox and prompt restrictions reduce accidental contamination. They cannot prove that agents lack all access to installed binaries. All arms share the same exporter-equipped fixture. Direct reads of Editor code or bridge internals are excluded. The official MCP can expose mutations, so inspect traces and use only a disposable Editor. Reopen the lab only after discarding its synthetic unsaved edit. Close the lab and remove just its generated directory when finished.
