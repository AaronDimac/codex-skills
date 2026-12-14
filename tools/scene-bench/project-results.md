# Three ways to inspect a Unity project

13 December 2026 · Windows · one production-sized project, disposable local clone

## Decision

Use the focused saved lookup for multiple names, duplicate paths and parent IDs. Use the live Transform view alongside it for unsaved differences. Prefer a short direct search for one known ID, or Git for a small textual change. The official MCP is a good choice when an Editor is open and current state matters, especially if the skill isn't installed. For dependency questions, verify the reference field and metadata scope independently. None of the configurations reliably reconciled every asset.

**The updated skill used 23.0% fewer gross tokens than the post-upgrade skill on 18 matched saved attempts, with 12 exact passes in each.** It used 5.47% fewer than raw and 26.69% fewer than MCP. It beat raw on cost in only 9 of 18 individual attempts and MCP in 8. Giving each of six workflow types equal weight yields 78,254 tokens per attempt for the skill, 77,430 for raw and 97,947 for MCP. There is no defensible universal cost advantage over raw. The skill consumed more uncached input and more elapsed time than raw. Gross usage is not a bill or a subscription allowance reading.

## Design and evidence

See the [dependency review](release-review.md) for the CLI 1.2.0 to 1.3.0 and Pipeline 1.0.1 to 1.1.0 upgrades and compatibility decisions. The [earlier synthetic experiment](results.md) used a different CLI build and fixture. Its costs are separate. No pre-upgrade agent comparison on this project exists.

The project campaign used ChatGPT subscription authentication, default tier, standalone Codex CLI 0.177.3 (SHA-256 `592e4116302d6db45eebcdabd1fc7d264e28f6fb68a26a8b1d75bbc8022766b6`), `gpt-6-luna`, medium, Unity 6000.0.67f1 and exporter 3.4.1. The main baseline included dependency and earlier synthetic fixes. The [runner](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/README.md) records the model catalog check, session model and effort, effective configs, binary and skill digests, outputs, turn timings and exact prompts locally. Every arm used the same reviewed repository instructions, ordinary shell and Git in the clone. No commits, global CLI replacement, API keys or paid API runs were needed.

- **A** received no specialized tools. The executable was absent from PATH. Generic Codex resource listings could still return empty lists.
- **B** registered the official CLI's stdio server directly with the project path. Unity MCP 1.3.0 advertised 192 tools. The measured profile allowed 25 names, 24 present. One unused occlusion settings name was absent. The reusable profile drops it. Neither Unity plugin nor skill was supplied. The restricted results apply to inspection only.
- **C** received the complete workspace skill plus the pinned CLI, Pipeline and live bridge. It could choose ordinary search independently. B and C had the same Editor and CLI. The raw arm had no sanctioned live route.

The test used a single warm Editor, saved master and development scenes, another scene, nested assets, scripts, settings, history and a controlled one-field prefab edit. A local scene setup changed a saved position and introduced an unsaved child. Independent Unity document scans linked local IDs, metadata searches resolved paths, Git established historical changes and fixture setup established live truth. Agent outputs were never used as keys. The main profile pilots demonstrated A's limitation and B and C reaching the correct scene. The runner checked source hashes, Editor session, idle state, model, agent tools and cumulative usage. It rotated arms and used new homes and threads except for deliberate follow-ups. Workspace access plus trace checks cannot guarantee complete isolation. The shared exporter and native tools remained on the machine. One retained raw turn declined a serialized read despite common instructions explicitly requesting it.

**Incident and exclusions.** Two initial campaigns were abandoned. A vendor restart interrupted one. In another, an unrestricted MCP agent called all 192 tools with empty arguments, including writes, despite read-only instructions. It saved the clone's dirty scene, added an object, generated a link file and entered Play Mode. Capture and script evaluation calls failed. The clone was closed, its scene replaced from the unchanged original, and the generated file moved aside. The entire comparison was restarted with a checked allowlist and a newly verified dirty fixture. No attempt from either interrupted session enters the following estimates. Those runs consumed 2,728,141 tokens. Prompt instructions alone are insufficient isolation.

## Matched saved results

The primary comparison uses the original 13 fresh questions with second trials on five of them. A and B are the same controls before and after. All C cases ran again after changes, later in time. Success requires every pipe-separated field in order, trimmed, with no extras. Accuracy is the mean fraction of matching fields, dividing by the larger field count. Failed attempts count in every cost denominator. Output and reasoning overlap, as do cached and total input. Gross equals input plus output.

| Arm | Exact | Accuracy | Gross | Cost of failures | Gross per pass | Median | Worst | SD |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Raw | 10/18 | 76.3% | 1,416,168 | 738,592 | 141,617 | 73,171 | 172,732 | 39,492 |
| MCP | 10/18 | 75.3% | 1,826,151 | 1,020,805 | 182,615 | 83,885 | 264,633 | 69,399 |
| Skill before | 12/18 | 82.1% | 1,737,654 | 608,552 | 144,804 | 96,421 | 183,562 | 39,222 |
| Skill after | 12/18 | 83.2% | 1,338,745 | 380,629 | 111,562 | 66,067 | 170,146 | 32,404 |

| Arm | Input | Cached | Uncached | Output | Reasoning | Calls / failed | Tool bytes | Wall s | Setup s |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Raw | 1,399,335 | 1,099,904 | 299,431 | 16,833 | 2,784 | 76 / 19 | 2,785,314 | 1,205 | 13.51 |
| MCP | 1,810,058 | 1,447,168 | 362,890 | 16,093 | 1,794 | 71 / 12 | 4,804,384 | 1,132 | 15.15 |
| Skill before | 1,720,524 | 1,276,672 | 443,852 | 17,130 | 1,478 | 90 / 11 | 2,960,517 | 1,200 | 12.69 |
| Skill after | 1,326,638 | 994,816 | 331,822 | 12,107 | 1,601 | 64 / 7 | 630,129 | 1,422 | 12.87 |

Wall time sums process durations. Setup measures harness preparation separately. Failures include nonzero search exits. Tool bytes measure emitted output, which may exceed context actually consumed. Separate retry, compaction, tool-definition and service costs cannot reliably be attributed. The first trial alone across 13 saved tasks used 1,072,727 / 1,336,430 / 1,345,042 / 1,025,684 tokens respectively.

### Costs and passes by workflow

Cells show gross tokens and exact passes. Savings are 100 × (control − final skill) / control. Negative means extra cost.

| Workflow | Raw | MCP | Skill before | Skill after | vs raw | vs MCP |
|---|---:|---:|---:|---:|---:|---:|
| Hierarchy | 366,773 · 2/4 | 487,846 · 2/4 | 476,126 · 2/4 | 204,115 · 3/4 | 44.35% | 58.16% |
| Components | 184,701 · 2/2 | 141,493 · 2/2 | 198,409 · 2/2 | 185,219 · 1/2 | −0.28% | −30.90% |
| Prefabs | 219,917 · 2/3 | 523,686 · 2/3 | 203,117 · 3/3 | 182,968 · 2/3 | 16.80% | 65.06% |
| Dependencies | 123,264 · 1/2 | 178,406 · 2/2 | 237,744 · 2/2 | 239,541 · 1/2 | −94.33% | −34.27% |
| Scene comparison | 338,886 · 3/4 | 404,370 · 2/4 | 408,251 · 3/4 | 366,114 · 4/4 | −8.03% | 9.46% |
| History | 182,627 · 0/3 | 90,350 · 0/3 | 214,007 · 0/3 | 160,788 · 1/3 | 11.96% | −77.96% |

## What changed

1. The default saved page returned about 16 KB without answering name queries. The new `objectNames` selector batches names, retains duplicate IDs, returns parent and local coordinates, and reports incomplete coverage. The first candidate used 297,023 tokens with four correct hierarchy responses. The final repeated anchor pair cost 48,081 and 48,135, down from 94,387 and 91,302. Duplicate-name trials fell from 183,562 and 106,875 to 49,159 and 58,740. One final answer reversed two parents despite correct IDs. All three baseline arms lost credit on one duplicate task for putting two correct names in a single field.
2. The Git helper hit denied child-process pipes in the Windows sandbox. The skill now recommends small direct diffs and checking the actual Unity record header on the corresponding side. The structured helper still depends on pipe access. No sandbox privileges were increased. All six initial working-tree attempts got the field and values right but returned incorrect IDs. The final skill succeeded once in two attempts and returned an unsupported ID once. Historical answers included formatting errors and confusion between a hint change and a signed zero. Verify IDs before acting.
3. The initial saved lookup alone improved live position accuracy from 1/2 to 2/2, but cost rose from 362,670 to 447,237. Agents read large ranges and tried unsuitable projections. Adding `-View Transform` reduced this to 177,248 over two correct trials with four or five calls each. The display values are rounded. The separate unsaved-child task grew from 77,759 to 136,387. A blanket live efficiency claim would be misleading.

The skill saved tokens on 13 of 18 paired saved trials relative to its earlier implementation. Its six misses changed composition. Gains in hierarchy, comparison and history offset losses in components, prefab order and unresolved references. The prefab answer followed GUID table order instead of joining each source entry to that table. Verify document order when it matters. Two additional reference triplets per question included fresh controls. The skill recovered the missing script on repeat. It first used a script GUID as a prefab reference, then returned the correct unresolved references but grouped each yes/no with its GUID. The strict failures stand. Narrow the reference field before searching metadata.

## Live and retained sessions

Raw correctly withheld unverifiable live values (0/3, 109,245 tokens). MCP achieved 3/3 at 463,379, or 154,460 per pass. The skill moved from 2/3 at 440,429 to 3/3 at 313,635, or 104,545 per pass, 32.32% below MCP. Raw was cheaper but had no live successes. The bridge served a previously generated result during a repeat with the same fixture. These are warm observations. There was no cold-start or live-disabled ablation. Use saved inspection for authored data and a live source for dirty flags and unsaved objects. Avoid inferring one from the other.

Three related prefab questions were also run as a single resumed thread per arm. Raw used 76,534 and missed all three, MCP used 189,373 and answered two, and the original skill used 168,949 and answered all three. Final skill increments were 53,278, 26,074 and 42,126, all correct. That is 121,478 versus 173,343 for the same first attempts in fresh threads, or 29.9% less. The retained skill beat its fresh total already on turn one, so these data cannot isolate a causal break-even point. No separate persistent index was introduced. The baseline pilots cost 18,824 / 53,025 / 45,521 tokens. They included different live work and are unsuitable as fixed initialization charges. Treat savings as workload dependent. The measured hierarchy benefit alone exceeds the aggregate margin over raw, so removing those tasks reverses the overall ranking.

## Reconciliation and held-out checks

A separate short merge review was graded manually against eight binary criteria fixed before execution. Credit required both sides of each change where applicable. Criteria covered instructor targets, omitted restriction, removed controller parent and script, added root with physics components, volume displacement, prefab hint pair, concrete safeguards and checks, and freedom from unsupported claims. Full success required all eight and at most 230 words.

Raw scored 1/8 (183,317), MCP 3/8 (205,116), and the skill 4/8 (125,200). All gave a useful safeguard recommendation. None explicitly noted the omitted restriction or supplied both correct hints. The skill blurred the distinction between an enabled component and an inactive owner. Raw also asserted an uncommitted scene edit without supporting evidence. No full success means no finite measured cost per successful review. Treat all three as investigation aids. Validate matches, ownership, hierarchy and overrides before merging.

Two frozen transfer questions covered another scene's parent and precise transform coordinate, then a reverse reference and script linkage. All six fresh answers were exact. Raw used 155,281 tokens (77,640 per pass rounded to even), MCP 148,621 (74,310), and the skill 152,338 (76,169). That is 1.90% below raw and 2.50% above MCP. These narrow results show transfer of the lookup, with no convincing overall token advantage. No further tuning used the answers.

## Accounting and reproducibility

The 166 project turns consumed **14,597,895 reported tokens** including all pilots, interrupted cohorts and repeats. The restricted main pilots used 117,370 over 142.6 seconds. Linear extrapolation suggested 2.70M and 55 minutes for 69 turns. Prior complexity justified a 12M soft stop. Three additional repetitions for nested prefabs brought the actual main campaign to 75 turns with pilots. The first candidate and milestone used separate 6M stops, and the supplemental review used 2M. No per-run allowance usage was available. The earlier synthetic effort consumed another 4,552,956 separately.

| Stage | Turns with pilots | Gross |
|---|---:|---:|
| Two excluded environments | 31 | 2,728,141 |
| Baseline | 75 | 6,545,252 |
| Focused inspection candidate | 11 | 1,023,600 |
| Milestone and transfer | 43 | 3,597,544 |
| Supplemental review | 6 | 703,358 |

The primary 18 saved attempts use the original controls. A separate sensitivity check replaced the controls for two reference questions with fresh runs and included one additional trial of each question. Across 20 attempts, raw completed 10 at 1,675,260 tokens, MCP 11 at 2,093,010 and the skill 13 at 1,604,463. These extra trials were selected after errors and do not replace the primary comparison.

Only aggregate findings are retained. The private project suite and per-run records were removed during cleanup, so the exact project comparison cannot be replayed from this repository. The measured skill digests start with da615a17 (baseline), 2fb7f421 (candidate) and 7f246b35 (milestone). The [lab instructions](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/README.md) cover independent reproduction on another authorized fixture. Only the disposable clone was launched. The original checkout matched its recorded HEAD, status, staged and unstaged diffs and individual modified file hashes after cleanup.

The small samples, strict formatting, changing service latency, different execution times for re-used controls, and a single Windows project limit inference. Repeats are descriptive, with no significance claim. The uncovered small-file and live workflows favor choosing tools per question. For further work, prioritize a targeted test of document-order reference resolution, stable identity checks when matching across unrelated scenes and safe Git fallback under restricted process permissions. The isolated misordering does not justify changing the reference schema or adding an index.
