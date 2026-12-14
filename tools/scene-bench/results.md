# Unity Scene Context evaluation, 12 December 2026

**Synthetic evaluation only.** The raw arm gave all five correct saved answers at the lowest total cost. The skill also answered five correctly but repeatedly fell back to shell inspection. The official MCP was the only baseline arm that recovered the unsaved component value. After the fixes the skill also recovered it twice. These observations justify fixing the failures. They do not establish a general advantage for any arm.

During this synthetic campaign the original test project was restricted to local use. A disposable copy was used locally for dependency checks and removed. Its original HEAD, staged state, porcelain status and binary patch hash matched the initial snapshot. A [subsequent authorized project comparison](project-results.md) used separate sessions and a newer Codex CLI. The measured synthetic MCP arm predated the inspection allowlist in the current runner.

## Separate local validation

After the synthetic runs, the [offline checker](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/check_saved.py) compared the reader against independent document headers, inline references and scalar flags in the requested project. It covered both named scenes, recent revisions and size-stratified prefab and asset samples. The first check exposed a script-reference mismatch. Some 32-character GUIDs were parsed as decimal numbers, including strings that resemble scientific notation. The shared reader now preserves hexadecimal GUID spelling in inline and block mappings. Repeating the check passed without changing the project's Git state. The detailed records are private. This correctness fix postdates the reported model trials and has no measured effect on model usage.

## What was measured

The [reproduction guide](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/README.md), [questions and answer keys](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/tasks.json) and [dependency review](release-review.md) accompany this report. The frozen suite uses a generated project with two approximately 627 kB scenes, nested 2–4 kB prefabs, a script, 360 identically named children, two synthetic commits, an unstaged property edit and an unsaved live change. The generator and Git diffs establish expected values. Only questions went to the model. Exact ordered fields determine success. Partial credit divides matching positions by the larger of expected and submitted field counts. No external judge was used.

All 27 baseline turns used standalone Codex CLI 0.177.1, GPT-6 Luna (`gpt-6-luna`), medium reasoning, the same subscription login and requested default service tier. The npm wrapper separately reported 0.177.3. The executable used by the runner had SHA-256 `c30054e1e11e6362f1f4f30ae50b0100cfc37fc5c5ff47a81ba541532fbbd8ef`. The baseline skill digest was `fb9e4179196c19ae0a903ea74e03ddaeb8524911369fcd38188e0bfc2025a312` after dependency updates and a prerequisite root resolver fix. Git history, shell access, Windows unelevated workspace sandbox and a single warm Unity 6000.0.67f1 Editor were shared. The runner rotated order, serialized work and checked fixture hashes and Editor identity. Every single task used a fresh home and thread.

- **A** had no supplied skills, Unity executable on PATH or registered MCP server.
- **B** registered the hash-verified Unity CLI 1.3.0's own `unity mcp --project-path` server over stdio. Its handshake reported unity-mcp 1.3.0 and 192 tools, including scene, asset, component, script and Editor commands. It needed a connected Editor with Pipeline 1.1.0. Its pilot called `editor_status` and `scene_list_open`. The Unity plugin and skills were absent.
- **C** had the full workspace skill, the same CLI and Pipeline and the schema-3 exporter. The pilot confirmed the intended live scene via the bridge. A home-only skill copy had been unreadable. Workspace installation fixed discovery. Calling the resolver in-process fixed a child PowerShell pipe denial without relaxing the sandbox.

This was practical isolation. A shell could theoretically locate an installed executable outside PATH. The exporter was installed in the shared project. Commands were restricted and reviewed, including two false positives from globs excluding Editor code. Configuration and session traces provide evidence of use, not proof of total filesystem isolation.

## Saved workflows

One trial per cell. Values are reported gross tokens. Percentages are 100 × (baseline − C) / baseline. A negative number indicates that C used more. Asterisks mark failed exact answers.

| Task | A raw | B official | C skill | C vs A | C vs B |
|---|---:|---:|---:|---:|---:|
| Parent, collider, inactive object | 68,267 | 252,803 | 97,019 | −42.1% | 61.6% |
| Script, nested prefab and override | 127,366 | 95,256 | 91,750 | 28.0% | 3.7% |
| Reconcile two scenes | 16,936 | 97,757* | 257,940 | −1,423.0% | −163.9% |
| Two commits and working tree | 64,225 | 59,354* | 60,508 | 5.8% | −1.9% |
| Duplicate and missing names | 29,938 | 29,791 | 58,521 | −95.5% | −96.4% |
| Total | 306,732 | 534,961 | 565,738 | −84.4% | −5.8% |

| Five saved attempts | A | B | C |
|---|---:|---:|---:|
| Exact successes | 5 | 3 | 5 |
| Mean field credit | 100% | 93.8% | 100% |
| Tokens per success including failures | 61,346 | 178,320 | 113,148 |
| Median / worst | 64,225 / 127,366 | 95,256 / 252,803 | 91,750 / 257,940 |
| Input / cached subset | 304,268 / 204,672 | 532,102 / 390,144 | 559,758 / 460,928 |
| Uncached input | 99,596 | 141,958 | 98,830 |
| Output / reasoning subset | 2,464 / 301 | 2,859 / 394 | 5,980 / 1,324 |
| Calls / process or MCP failures | 19 / 3 | 19 / 1 | 32 / 1 |
| Emitted tool bytes | 2,037,804 | 4,570,468 | 749,400 |
| Wall seconds / additional setup seconds | 156.08 / 3.38 | 177.78 / 4.04 | 231.17 / 3.85 |

B misidentified the new root as Gate instead of West. On history it returned two zero counts instead of one. The latter is a format failure with substantively correct values. Even crediting it gives B 133,740 tokens per success. B's saved results reflect agent strategy with MCP available. They cannot be attributed exclusively to MCP calls.

Each workflow contributes one observation. Averaging the five percentage changes equally gives −305.4% vs A and −39.4% vs B, dominated by the inexpensive raw comparison. The raw agent used a single bounded Git comparison. C searched common fields and emitted about 300,000 characters in one command. C produced fewer total tool bytes but more gross tokens, illustrating why response size alone is insufficient.

## Live coverage and retained context

| Arm | Gross tokens | Answer |
|---|---:|---|
| A | 34,879 | All unknown, including the retrievable saved value |
| B | 133,498 | Trial, dirty, live 83, saved 49 |
| C | 331,419 | Trial, dirty, live unknown, saved 49 |

C used 850.2% more than A and 148.3% more than B. Only B succeeded. Cost per full live success is undefined for A and C. No agent asserted that saved 49 was the current live value.

A's retained session used 212,189 then 133,784 incremental tokens, 345,973 total, against 195,633 in two fresh sessions. The follow-up had only 5,846 uncached input tokens. Its final cumulative CLI counters agreed with the session totals. Adding those cumulative counters to the first turn would double-count it. B used 243,079 and 395,290 tokens (638,369 total versus 348,059 fresh). C used 118,109 and 88,097 tokens (206,206 total versus 188,769 fresh). All six answers were correct. C used 40.4% fewer tokens than A and 67.7% fewer than B across the retained pair, but even C cost 9.2% more than its own fresh pair. The retained tasks ran just once per arm. The unscored pilots consumed 36,129 / 56,058 / 74,418 tokens and included real work. They cannot isolate initialization costs. No separate indexing step ran. No break-even estimate is supported.

## Changes and limits

All five C saved traces contained pipe-denial evidence. Process exit status alone missed structured helper errors. Optional Git discovery now tolerates launch denial during working-tree reads, while Git-only requests fail closed. A denial fixture verified that a nested source still resolved to Module.prefab. The live agent omitted the necessary projection and used a component-qualified field. The exporter rejected the query before echoing its ID, causing a misleading identity failure. The clients now catch missing projection lists locally, without trusting unverified responses. A focused live query on the same Editor returned 83. The guide now distinguishes property paths from component filters and recommends bounded searches and direct comparisons where appropriate.

## Targeted retests

The updated skill digest was `463151b9c646c86913f580f8e7f08f7ade6c0132dfe64204455b05fc1f739ac8`. The A and B pilot records were reused after verifying unchanged configurations and Editor identity. A fresh C pilot used 57,279 tokens.

| C task | Baseline | Updated | Observed reduction |
|---|---:|---:|---:|
| Reconciliation | 257,940 correct | 280,697 correct | −8.8% |
| Dirty scene, warm artifact | 331,419 incomplete | 107,774 correct | 67.5% |
| Dirty scene, fresh artifact | Same baseline | 93,676 correct | 71.7% |

In the updated comparison the agent read both assets successfully but still tried an inapplicable VCS comparison and then fell back to several searches. The raw-first advice did not produce a demonstrated token saving. The Git launch fallback is retained for coverage. A Git-only operation can still fail under this sandbox.

The first updated live run used an exporter result from manual validation. It is a warm case with prior artifact exposure. After removing only that artifact from the lookup path, another independent session returned the exact four fields with live provenance and no shared result. The two successful runs averaged 100,725 tokens, a range of 14,098. They cost 19.3% and 29.8% less than B's single successful run. The raw arm could not observe the unsaved value. This is evidence of recovered coverage. One failed baseline and two differently warmed successes cannot isolate a causal token effect or establish steady-state variance. A mistyped saved query still caused a retry in the fresh run.

## Frozen validation

After freezing implementation changes, each arm answered the same five-field transfer question. The key was `Rack238|Dock|SphereCollider|0|8`. None passed exact scoring. Each received 80% field credit. A supplied an unsupported parent relationship instead of Dock (177,628 tokens). B shortened SphereCollider to Sphere (122,329). C supplied Slot as its own parent (204,582). B's abbreviated type is understandable to a developer, while the other two errors affect hierarchy interpretation. The prespecified scores stand. C used 15.2% more than A and 67.2% more than B. No cost per full success can be computed. There was no tuning against these answers.

## Cost and scope

No cache, background index or persistent CLI transport was added. The projected 27 non-pilot turns at the pilot mean would have cost about 1.50 million tokens and 24 minutes. The soft 2.4 million campaign budget stopped at 2,419,805 after the first retained conversation. The owner authorized up to two million additional synthetic tokens. Completing both remaining retained sessions brought the baseline to 3,264,380. Five earlier diagnostic pilots consumed a further 244,611 reported tokens outside that budget. This is gross telemetry, not a subscription allowance estimate.

The 34 recorded turns cost 4,308,345 gross tokens including the additional 1,888,540. Including separate diagnostic pilots brings the observed total to 4,552,956. The remaining approved headroom was smaller than several single trials. Only affected tasks were retested. No matched post-change full-suite total, reliable population-level ranking or separate compaction cost is available.

For now, prefer raw tools for literal counts, short Git histories and closely related text scenes. Use official MCP for live state when a connected Editor is available. Consider the skill for structured identity, prefab provenance or selective projections, and verify coverage before relying on its results. No measured threshold justifies loading it for every question. Use saved bytes for authored evidence and explicitly compare against live values when unsaved changes matter. A single generated lab with stable identifiers, short answers and mostly single trials cannot predict performance on real projects with reordered objects, missing references, cache invalidation or ambiguous reconciliation.
