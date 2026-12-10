# Study design and measurement

The study asks how much model input an agent needs to answer factual Unity scene and prefab questions when it can use Scene Context. The control reads raw Unity YAML with ordinary tools. The treatment submits read-only requests to a responsive Editor through the skill. Both work from the same saved project content so they can establish the same facts.

## Environment

| Setting | Value |
| --- | --- |
| Host | Windows, standalone Codex CLI workers |
| Worker executable | Codex CLI `0.172.0` |
| Model and reasoning | `gpt-6-luna`, `high`, identical in both arms |
| Unity Editor | `6000.0.67f1` |
| Treatment dependencies | Unity CLI `1.1.0` and registry Unity Pipeline `1.0.1` |
| Version identifiers | Unity CLI contract 5, benchmark report format 7, workflow protocol 3, answer contract 2 |
| Time limits | 300 seconds per turn and 600 seconds per conversation |
| Repeats | Three per workflow, with one per workflow in the Bruce Power fresh-session check |
| XR-Apiary project Git commit hash | `e23239a7b0908b540d5491b15cc3f0cacbfe1b07` |
| Bruce Power Git commit hashes | Parent project `7be69c9efb7927066a8ee4424a2e9b2c7bf572a8`, shared-assets submodule `91d7f85ea0c2cd96eeb1e3b6c0126208d2597f03` |

Both projects were disposable checkouts with provisioned dependencies. The Git commit hashes identify the exact snapshots of each project and, for Bruce Power, its separately versioned shared-assets submodule. The reviewed pack hash, Unity CLI executable hash, source report hash, and plugin manifest version recorded by the runner are in [runs.csv](evidence/runs.csv). The skills repository's Git commit hash `64dbc0128980e74c1b1efb995315ac4a3b243547` identifies the compact helper and live benchmark runner after these iterations.

The earlier XR-Apiary batches used development snapshots. The **frozen-question retest** kept the original XR-Apiary prompts, expected answers, and grading rules fixed while testing the compact helper. The **held-out test** used a separate set of XR-Apiary questions to check the refined helper on tasks set aside during tuning. For **cross-project validation**, Bruce Power reused the improved skill from those XR-Apiary tests with its own project-specific questions. That checks whether the improvements depend on the project used for tuning. The skill instructions, compact helper, and exporter matched the held-out version. The benchmark documentation and project fingerprint ordering changed between the two runs.

## Conditions and sequence

| Condition | Access in measured conversations |
| --- | --- |
| Dry YAML | Ordinary shell, file, and Git tools with saved project data and relevant C#. Zero enabled skills, no discoverable Unity CLI, and no bridge write grant. |
| Scene Context | The packaged skill, pinned Unity CLI, and a writable exporter bridge under `Library/AgentContext` for the selected Editor. Read-only project inspection and relevant C# reads. |

Both arms used a dedicated authenticated Codex profile, isolated scratch workspaces, elevated Windows workspace-write sandboxing, and disabled shell networking. The launcher disables MCP, plugins, apps, hooks, memory, web tools, and delegation. It verifies tool inventories and runs sandbox and smoke checks before scoring. Repository instructions are captured, and benchmark restrictions govern tool access. Visible commands, tool events, and project fingerprints provide the isolation audit. The audit covers observed activity and the configured sandbox.

Each scenario supplies a fixed brief, three prompts, and the same public answer schema to both arms. Every repetition starts a fresh conversation for each arm. The launcher alternates which arm runs first between pairs. Follow-ups resume the exact worker session without grading feedback. Workers ran sequentially. The launcher checks project files, Git state, the reviewed pack, instructions, and the skill payload around the conversations.

## Ground truth and scoring

Expected values came from independent readings of serialized Unity records, linked component and listener IDs, GUID metadata, and C# where relevant. Ground truth was reviewed before model execution. The reviewed answer schema fixed type, field spelling, order, and identity representation where they mattered. The workers received the questions and public schema. The expected values, evidence quotes, and private review material stayed with the grader.

A required check verifies one fact from the answer key, such as a listener's target or a prefab's source path. A correct conversation passes every required fact and answer-format check across all three turns. A counted pair contains two correct conversations for the same questions and passes the final benchmark validation, including project-state and isolation checks. The accuracy ratios report checks passed per agent within those pairs. The score covers structured facts, with prose quality and play-mode behavior outside its scope.

## Token accounting

The input metric is the model input reported by Codex. It covers the model context across tool calls and follow-up turns, including prompts, instructions, tool definitions and tool responses as accounted for by the CLI. The reports cannot attribute an exact number of input tokens to each individual source of context.

A worker's usage event is cumulative across a resumed conversation. The first turn uses its reported counters directly. Later turns use the difference from the previous cumulative counters. Summing the three verified deltas gives conversation input. The publication includes cached input within total input and supplies uncached input as a diagnostic through subtraction. Tool-output bytes and command counts measure tool activity in their own units. Unscored smoke turns are outside the measured totals.

For a batch, compute `100 × (sum(dry input) − sum(Scene Context input)) / sum(dry input)`. For median savings, calculate the percentage for every pair and take the median of those percentages. A large dry conversation contributes more weight to the aggregate and the same weight as other pairs to the median. See the [evidence data and column definitions](evidence/README.md).

## Live Editor and cache provenance

The launcher checks one responsive Editor session around live conversations and verifies query results for reviewed assets. Saved evidence from the clean checkout is the reference for both arms. In successful measured live pairs, Scene Context used the Editor bridge. An Editor result can be newly computed or reused by the same live session after the exporter matches its request and content fingerprint. The evidence records both counts.

The main Bruce Power batch reused 27 eligible Editor responses in the live session. The fresh-session check began with a different Editor session and no question-specific prewarming. It computed eight eligible responses and reused two during the run. Model prompt caching is a separate mechanism with its own counters. A fresh Editor session does not reset model prompt caching.
