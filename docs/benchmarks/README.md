# Agent Skills benchmarks

| Question | Evidence |
| --- | --- |
| When should I use saved lookups, raw search or Unity MCP? | [Project comparison](../../tools/scene-bench/project-results.md) and [synthetic trials](../../tools/scene-bench/results.md) |
| Can a shorter prompt preserve review quality? | [Documentation comparison](documentation-real-repository-comparison.md) and [Windows wizard pilot](windows-wizard-prompt-pilot.md) |
| Which callback facts can a saved lookup recover? | [Saved callback comparison](unity-saved-callback-comparison.md) |

## Live Unity queries

We use **Project A** for the Unity XR project where we refined the queries and **Project B** for the project where we tested whether the changes carried over. Both names are aliases.

We compared Unity Scene Context with a dry agent reading raw Unity YAML. Both agents answered the same questions about the same saved assets. Scene Context gathered evidence through a responsive Unity Editor.

The compact live queries reduced total input by **43.5% on new Project A questions** and **56.6% on Project B**. Repeating the Project B check in a fresh Editor session yielded **35.0% savings**.

- [Study design and measurement](methodology.md)
- [How to benchmark a different Unity simulation](replication.md)
- [Machine-readable evidence and calculation guide](evidence/README.md)

## Results

A **pair** is one dry conversation and one Scene Context conversation answering the same three questions. A **required check** is one fact the grader verifies against a private answer key, such as the callback method name or the prefab asset's permanent ID (GUID). A pair **counts** toward the savings figures once both agents pass every required fact and answer-format check across all three turns and the run passes validation. For example, **51/51 per arm** means each agent passed 51 factual checks across the six counted Project B pairs. These figures describe accuracy in the counted pairs. Input totals include model-cached input.

The batch names tell you which questions and skill were used:

- **Frozen questions** are the original Project A questions, expected answers, and grading rules. Keeping them fixed let us test whether the improved skill could do the same work with fewer tokens.
- **Held-out questions** are separate Project A tasks we kept out of the tuning process. They test whether the changes also help with new work in the same project.
- **Cross-project validation** tests whether the improved skill carries over to a different Unity project. We brought the compact-query skill first tested on the frozen Project A questions, including the later refinements, to Project B and evaluated it on new questions drawn from Project B's own assets.

| Project and batch | Pairs | Dry input tokens | Scene Context input tokens | Aggregate savings | Checks passed per arm |
| --- | ---: | ---: | ---: | ---: | ---: |
| Project A, initial live implementation | 4 | 948,341 | 1,931,514 | −103.7% | 28/28 |
| Project A, compact queries on frozen questions | 6 | 1,531,913 | 1,278,020 | 16.6% | 42/42 |
| Project A, held-out questions | 6 | 1,407,437 | 795,474 | 43.5% | 48/48 |
| Project B, cross-project validation | 6 | 1,553,378 | 674,018 | 56.6% | 51/51 |
| Project B, fresh Editor session | 2 | 455,964 | 296,366 | 35.0% | 17/17 |

Aggregate savings compare the two token sums in a row. A negative value means Scene Context used more input. Each row is a separate comparison. The initial and frozen Project A batches share a question pack and contribute different numbers of counted pairs.

## What changed between runs

### Project A initial run and retest on the original questions

The original questions covered platform-button callbacks and the nested prefab sources behind the main menu. The initial live implementation used more input on both workflows in aggregate. It returned fewer tool-output bytes, but the agent made repeated documentation reads, verification calls, and separate path and GUID lookups.

We added a compact helper that returns a named object's callback wiring or immediate prefab source in one response. It looks up the source path and GUID in the same Editor session. On the original questions, four of six pairs saved tokens, with a median saving of **34.0%**.

Two valid retest pairs still used more input. One callback pair cost 152.3% more after the agent made extra calls to relate the Editor's global object IDs to the requested IDs inside the asset file (fileIDs). One prefab pair cost 20.0% more after the agent tried to pass an Editor status token, a short-lived record that the Editor was ready. We updated the helper to return verified signed local fileIDs on request and accept a fresh status token for follow-up calls.

### New Project A questions

We tested the refined helper on wrist-menu navigation and prefab origins in a second scene. We checked the expected answers against serialized evidence before the first model run on those questions. All six pairs saved tokens, with a median saving of **46.1%**. Wrist-menu navigation saved **27.3%** in aggregate and prefab tracing saved **57.7%**.

### Project B cross-project test and fresh Editor check

To check for **overfitting**, where a change helps mainly on the project it was tuned against, we took the improved compact-query skill from the Project A retest and held-out run into Project B. The skill instructions, live helper, and Unity exporter matched the held-out Project A versions. We wrote Project B's questions and answer key from its own scenes. They covered ordered menu callbacks in one scene and immediate prefab sources in another. All six pairs in the three-repeat batch saved tokens, with a median saving of **57.2%**.

The fresh-Editor check reran the Project B questions once per workflow in a new session to see whether savings held when the Editor had to compute new results. Prefab tracing saved **66.6%**. Menu callback inspection used **25.6% more input** with Scene Context. The final question about which script receives the callback took five shell commands with Scene Context and one with the dry control. Returning receiver-script evidence in fewer steps is a next improvement to test.

Prefab tracing showed the more consistent cross-project benefit, saving **63.8% to 70.3%** across all four Project B pairs. These observations cover two related Unity XR projects, six distinct workflows, and one model configuration. They establish factual accuracy on the published pairs and support transfer to similar tasks. The study leaves broader task coverage, play-mode behavior, and other model configurations open.
