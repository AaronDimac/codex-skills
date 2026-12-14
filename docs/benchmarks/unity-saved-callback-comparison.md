# Unity evidence pilots and saved callback comparison

On two saved callback questions from one private Unity project, an improved Scene Context helper used **12.4% fewer total input tokens** than raw YAML inspection across two runs per arm. All six runs returned the exact independently checked answers. This is a small, task-specific result, not a general estimate for Unity work.

## Saved callbacks: method and results

Each fresh worker answered the same two questions in one turn: list ordered callbacks, target object names and file IDs, and serialized Boolean arguments when present. The answer key came from targeted examination of saved scene records and GUID metadata. The scene was unchanged throughout. No full private scene or answer key is included here.

The raw arm could use general read-only text and parsing tools, but not Unity-specific semantic helpers. The original and improved arms could use available read-only tools and their respective skill snapshots. All arms used saved bytes; live Editor state was not evidence for these questions. A helper that creates temporary Git commits was excluded from the treatment in accordance with the no-commit constraint. The model was `gpt-6.1-terra` with medium reasoning. Runs were sequential against the same saved project, with warm shared caches; the order was raw 1, original 1, improved 1, a discarded improved trial, improved 2, original 2, raw 2.

| Arm | Input tokens | Uncached input | Output tokens | Exact results |
| --- | ---: | ---: | ---: | ---: |
| Raw YAML | 232,896 | 15,424 | 2,198 | 2/2 |
| Original skill | 266,704 | 15,824 | 2,234 | 2/2 |
| Improved skill | 203,963 | 12,731 | 1,897 | 2/2 |

The improved skill reduced total input by 23.5% versus the original and uncached input by 17.5% versus raw. The [per-run data](evidence/unity-saved-callback-runs.csv) includes cached input, duration, tool calls and tool-output bytes. These are cumulative model usage, not source-file token counts or a cost estimate. With two repetitions, shared caching and a single scene, neither timing nor savings should be generalized. This saved-only comparison also does not measure live Editor workflows or directly compare with the earlier live benchmarks.

The original helper returned callback identities but required another raw lookup for static Boolean arguments. The improved helper adds a typed, state-labeled `argument` to saved callback records for supported static modes; both improved workers answered without reading raw scene lines. The improvement also covers object, integer, float and string modes, with missing and unsupported values represented explicitly. Its behavior is checked with a synthetic fixture, including reference resolution and output limits.

One initial improved trial completed before it found the parent project instructions. It was discarded and rerun with the instruction path explicit for all second repetitions. The discarded two-turn trial consumed 228,616 input tokens, including 216,960 cached, and 2,184 output tokens; it is excluded from the table. The first repetitions found the parent instructions during their runs; one original-skill worker made a read-only query before doing so.

## Live receiver-script evidence

This synthetic fixture ran on Windows on December 10, 2026. No Git commits were created.


A disposable Unity 6000.0.67f1 project contained a saved scene with one button, one persistent UnityEvent listener, and a MonoBehaviour receiver. The expected receiver script was `Assets/FireAlarmReceiver.cs`. Both conditions used the same live Editor session and verified the listener method and receiver script.

The baseline called the compact callback helper, then looked up the receiver's component details. The candidate returned the receiver script with the callback. Five pairs ran sequentially, alternating condition order. The Editor and its caches were shared. Both arms used the experimental exporter, and the baseline wrapper omitted the new field. The baseline therefore includes the new exporter's script lookup overhead; this is not an exact comparison with the old exporter or a first-query measurement.

| Measure | Baseline | Candidate |
| --- | ---: | ---: |
| Correct pairs | 5/5 | 5/5 |
| Helper calls per run | 2 | 1 |
| Evidence bytes per run | 2,852 | 694 |
| Mean elapsed time | 3,330 ms | 2,207 ms |
| Median elapsed time | 3,303 ms | 2,191 ms |

Evidence bytes count the callback output and, for the baseline, the receiver details read from the Editor artifact. The candidate reduced these bytes by 75.7% and mean elapsed time by 33.7% in this fixture. This measures helper output and elapsed time, not model tokens, end-to-end agent performance, or accuracy across real projects. It does not measure tasks that do not need a receiver script, where the additional field adds output instead.

The change was retained as an additive field. It identifies the resolved receiver component's script, which can differ from the file declaring an inherited callback method. Native components, unresolved references, and older exporters may yield an empty or missing path. Unity Editor fixture checks cover a managed receiver and native components; broader project and platform coverage remains open.

As a separate behavioral check, one fresh worker per condition answered the same receiver question against a shared live Editor, sequentially. Both identified the listener, receiver component, and receiver script and read the script to establish where the method was declared. The baseline worker reported a callback query followed by an object-details query; the candidate reported the callback query alone. The candidate's live result was cached from the same Editor session. The scene hash stayed unchanged during the candidate run. These are worker-reported calls from one pair, not a controlled token or timing comparison.


## Unity Pipeline 1.1.0 pilot

On December 10, 2026, we installed `com.unity.pipeline` 1.1.0 using Unity CLI 1.2.0 with `--no-skill` in a disposable Windows project. Unity 6000.0.67f1 resolved the registry package and opened a small saved scene. The real project was not involved. No Git commits were created.

The CLI reported the fixture's Editor ready. Its console status showed no errors or warnings and no compilation failure. `editor status` reported `sceneDirty: false`. A depth-zero `scene get_hierarchy` query returned the scene roots and their component types. The current Scene Context diagnostics validated CLI status, command discovery, console status, and console reads. A live callback query also returned the expected listener and receiver script.

The hierarchy result in this fixture did not include callback listener identities or the receiver script, so it did not replace Scene Context's focused callback projection. The new `sceneDirty` signal describes open scenes or an open prefab; it is not interchangeable with the exporter's active-scene freshness contract. These observations support further experimentation, but do not establish that new Pipeline commands reduce agent work.

At the time of this pilot the recommended Pipeline target was 1.0.1. The [subsequent dependency review](../../tools/scene-bench/release-review.md) documents the upgrade to 1.1.0. This single happy-path check did not validate blocked-dialog timeouts, dirty scenes, deeper or ambiguous hierarchies, other Editor versions, macOS/Linux, or a full installer upgrade and recovery cycle. Do not interpret it as qualification of 1.1.0 for automatic installation.

## Unity evidence-routing prompt pilot

On December 10, 2026, two fresh Codex CLI 0.172.0 sessions per condition received five hypothetical evidence-routing scenarios: a responsive Editor with unsaved changes, explicitly saved working-tree bytes, staged Git content, an unavailable Editor, and a historical revision. The default model identifier was not captured. Workers received the skill text inline and did not call tools. Condition order was reversed for the second repetition.

The baseline was the current Unity Scene Context skill after the receiver-script change. The candidate changed its live-workflow sentence to say that current questions should use the Editor when live or unsaved state matters, and that a known unavailable Editor calls for saved inspection with its evidence limitation stated. All four responses chose the appropriate source for all five scenarios and explicitly said saved bytes cannot establish unsaved Editor state.

| Measure across two runs | Baseline | Candidate |
| --- | ---: | ---: |
| Correct scenario routes | 10/10 | 10/10 |
| Total input tokens | 34,748 | 31,940 |
| Cached input tokens | 22,784 | 22,784 |
| Output tokens | 661 | 622 |

This test measures decisions from supplied scenarios, not actual tool selection, failed Editor probes, latency, or complete agent workflows. The input-token difference varied substantially between the candidate's two runs despite nearly identical prompt lengths, so it cannot be attributed to the wording. The existing instructions already select saved state when it is explicitly requested or the Editor is unavailable. The routing wording remains unchanged pending evidence from real workflows.
