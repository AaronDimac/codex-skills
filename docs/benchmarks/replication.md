# Repeat the benchmark with another Unity simulation

Use the same comparison design with new questions and independently reviewed answers for the new project. Keep the simulation-specific work in the private scenario pack. The [workflow runner reference](../../plugins/unity-scene-context/skills/unity-scene-context/references/benchmark.md#prepare-and-review-scenarios-without-model-usage) contains the definition schema, exact commands, and report contract.

## Prepare the project and questions

1. **Choose a disposable snapshot.** Record the Unity project revision and any submodule revisions. Install the skill's exporter and pinned dependencies in the copy. Open a saved scene in Unity, wait for imports and compilation to finish, and keep the Editor idle. Use the same saved asset bytes for both agents. Record the Editor, Codex CLI, model, reasoning, skill revision, and dependency versions.
2. **Select representative tasks before measuring.** Choose questions people actually ask about the simulation. A small study might include tracing a callback, comparing two objects, and following prefab dependencies. Give each workflow three related turns so the benchmark also measures follow-up context. Include both focused lookups and questions that need multiple pieces of evidence. Keep a separate question set for checking any subsequent skill changes.
3. **Establish ground truth independently.** Verify the expected facts from serialized records and metadata, with source code where relevant. Specify exact types, ordering, identities, and acceptable alternatives in the rubric. Resolve ambiguous object names and source scopes so both agents can determine the intended target. Check that the live Editor and the saved project expose equivalent facts. Keep the answer key, evidence extracts, and review hashes outside the checkout and worker workspaces.

## Run the comparison

4. **Fix the two conditions.** Give the dry control ordinary tools for raw YAML and give the treatment the isolated skill and live Editor bridge. Use the same questions, answer schema, model settings, time limits, and source snapshot in both arms. Use a dedicated Codex profile and verify the configured Windows sandbox and worker inventories before measuring. The [live runner instructions](../../plugins/unity-scene-context/skills/unity-scene-context/references/benchmark.md#run-the-reviewed-pilot-explicitly) cover preflight and launch options.
5. **Repeat each paired workflow.** Use three repeats for a first comparison with the published batches. Start each pair with fresh sessions and keep follow-up questions in their assigned conversation. Keep the Editor and project state stable during a batch. If it matters whether the Editor computes or reuses a result, run a separate check in a new Editor session and record that difference. Record saved-state fallback separately from live measurements.

## Check and report the result

6. **Validate the sample before drawing conclusions.** Confirm that the dry control stayed dry, that treatment used the intended Editor session, and that the asset snapshot and all required facts passed validation. Keep the original private reports and transcripts for authorized review. Use the same correct-pair criteria as the published results when comparing figures.
7. **Report the trade-off by workflow.** Show sample sizes, both token totals, aggregate and median savings, and accuracy. Keep costlier valid pairs in the analysis. Compare uncached input separately when it helps explain a result. Tool calls and output bytes can explain where context accumulated. Publish a redacted table of per-pair counts so readers can reproduce the arithmetic.
8. **Check transfer after any tuning.** First, rerun the original questions with the grading rules held fixed to see whether the skill change helped. Then use new questions set aside during tuning. To check for overfitting to one simulation, carry the improved skill into a different project and create questions from that project's own assets. Describe what cost extra in the earlier run, how it shaped the skill change, and what changed in the results. Keep conclusions within the scope of the tested projects and workflows.

See the [published XR-Apiary and Bruce Power results](README.md) for an example of how to present a cross-project comparison.
