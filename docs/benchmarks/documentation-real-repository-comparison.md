# Documentation skill comparisons

Twenty independent worker runs compared the full Documentation skill with a shorter candidate on five historical tasks from this repository. **Keep the full skill for now:** the candidate saved 6.5% of total input across all runs, but used more on two tasks and missed checks. This small, noisy study does not establish a reliable quality-neutral improvement. It extends the narrower synthetic prompt pilot below.

## Real-repository comparison

### Design

For each task, we archived the implementation revision, restored the named task's documentation from its parent, and made four identical copies without Git metadata. Two fresh workers used the full skill and two used the shorter candidate. They used `gpt-6.1-terra`, medium reasoning, the same task text and identical skill frontmatter, and were instructed to avoid network, Git, other variants and shared writes. The historical snapshots and rubric were prepared before the runs. Workers ran concurrently, so durations include contention. Isolation was instructed and checked in transcripts, not enforced by a separate operating-system boundary. Some workers ran the plugin validator, which internally reads the historical local skill file but did not emit its contents.

| Task | Implementation revision | Snapshot SHA-256 | Work |
| --- | --- | --- | --- |
| Menu | `f6ed896` | `723378337058e9a11829a2c6e4e7bd1c4caf45acbf2a54de2455b003e3284763` | Document interactive installation and existing scripted routes. |
| Scopes | `1dfde0a` | `39f36bbf48b67f64097c8d8a2b63d6ebd8a6e3183c6d8f0450b0c4af4124d2c8` | Explain recommended scopes across installers and entry points. |
| Session | `748df12` | `c62f6e0ff7ad3f798a3b6caaeb32b4fe37b1837dca2ad9d216098d0687b42666` | Update Unity Editor identity, freshness and cache guidance. |
| CI audit | `1bb0ac9` | `bd94a2adc9815728a0ccc4f2cbdc6d6a33cd465cce16faf87a79a0e09e7b79e8` | Review contributor verification instructions without edits. |
| Packaging | `ef1a7e5` | `195a4a4e00b608d974f8ad7f0df16b34a11c444e4bbfd263dbb8c19d887dede9` | Replace obsolete publishing instructions with build and verification guidance. |

The full and candidate skill files used SHA-256 `d28fc3221b7a0120f9bb97f6f14dab5c60659ad25cca397827ddf6146d6b3bbd` and `c2d819f875ceb1b9751260d6fb7f6f73755b00acd0f01b9032bf5b7048887ec1`, respectively. Independent reviewers graded anonymized outputs against task-specific criteria. A second blinded review of session guidance checked consistency with unchanged documentation; it found issues the first review missed. The [per-run data](evidence/documentation-real-runs.csv) retains the original rubric result and this additional check separately.

### Results

Input includes cached input; negative savings mean the shorter prompt used more. All attempts are included in this table, even when a criterion was missed.

| Task | Full input | Short input | Savings |
| --- | ---: | ---: | ---: |
| Menu | 724,765 | 848,722 | −17.1% |
| Scopes | 764,352 | 852,828 | −11.6% |
| Session | 1,230,701 | 1,000,961 | 18.7% |
| CI audit | 416,321 | 300,881 | 27.7% |
| Packaging | 602,813 | 494,401 | 18.0% |
| All | 3,738,952 | 3,497,793 | 6.5% |

Uncached input was 262,856 versus 221,889; output was 27,981 versus 28,751 tokens. The scopes task missed one criterion in one run of each arm: the full run omitted that the wizard applies one scope to all selected skills, while the short run omitted marketplace installation's user scope. One short CI audit omitted an explicit note that the portability workflow is manual; this is a rubric completeness miss, not an established false claim. The second session review found stale troubleshooting guidance in one run of each arm, and an additional cache-lookup error in the short run. The initial session grader had passed all four.

Using only the six matched repetitions where both arms met every original criterion and the additional session consistency check, full input was 2,139,345 and short input was 2,101,678, a 1.8% reduction. This subset is selected after observing quality and is descriptive, not an unbiased estimate. It includes both menu pairs, both packaging pairs, and the second CI and session pairs. The other four pairs remain visible in the all-run totals and CSV.

Two runs per task, one model configuration, shared caches, concurrent timing, and model-based reviewers limit generalization. Input totals count cumulative usage including cached tokens; they do not measure monetary cost or fresh prompt size. The results do not rule out a better short prompt. A useful next experiment would target the omitted cross-document consistency and scope details, then use new tasks and more repetitions before adoption.

Following this comparison, the full skill gained a focused check of related unchanged guidance and differences in defaults and scope across entry points. This targets the observed misses; the revised skill has not yet been benchmarked, so an improvement is not established.

## Synthetic prompt pilot

This earlier pilot used synthetic fixtures on Windows on December 10, 2026. No Git commits were created.


The baseline was the repository Documentation skill (SHA-256 `E7E2F77CF38C3539C3B2984F537F452F2B62953D224FA8E28BEB63A169E91D7A`). The [short candidate](evidence/documentation-prompt-candidate.md) was an experimental rewrite (SHA-256 `BE8C450033D79FC487322E889810A08A42699C503E5D358EFAD00DF2BA4637C1`). The [fixture generator](https://github.com/AaronDimac/codex-skills/blob/main/docs/benchmarks/evidence/documentation-prompt-fixtures.py) records the synthetic repositories and task prompts.

Three tasks asked for an API migration guide, an onboarding README, and a documentation review. Each prompt received all source files inline and instructed the worker not to call tools. Two fresh Codex CLI 0.172.0 sessions per task and condition ran sequentially, reversing condition order in the second repetition. The CLI used its default model; the model identifier was not captured. Sessions received the same task and evidence within each pair. Total input includes cached input. The task fixtures and outputs were reviewed manually for the requested API defaults and migration, the first-check instructions, and the three documentation inaccuracies.

| Measure across six runs | Baseline | Candidate |
| --- | ---: | ---: |
| Runs meeting the task checks | 6/6 | 6/6 |
| Total input tokens | 109,370 | 97,816 |
| Cached input tokens | 71,936 | 56,960 |
| Output tokens | 1,965 | 1,848 |
| Total elapsed time | 57.8 s | 53.4 s |

Candidate total input was 10.6% lower, but uncached input was 40,856 versus 37,434 for the baseline. Cache state was not controlled, so token counts do not establish a cost saving. Two earlier attempts to run a repository-editing worker failed because the nested sandbox could not start commands; their 148,645 input tokens and 455 output tokens are excluded from the table and produced no document changes.

### Follow-up with fixture access

To test actual source discovery, eight fresh workers then operated on separate copies of the fixtures using the same inherited model settings: one per condition for the API, onboarding, review, and a [multi-file audit](https://github.com/AaronDimac/codex-skills/blob/main/docs/benchmarks/evidence/documentation-audit-fixtures.py). They were instructed to use only the assigned prompt and fixture; paired workers ran concurrently, so elapsed time is not comparable. Worker token usage was not captured.

Both API edits covered the signature, defaults, keyword-only options, retry scope, and migration. Both onboarding edits gave a working PowerShell first check, which their workers ran successfully; neither worker could run `make`. Both reviews found the three seeded inaccuracies. In the multi-file audit, both identified the broken link, incorrect overwrite and timestamp defaults, unsupported safe-retry claim, and missing first-use context. Both recognized that the abbreviated `--out` option is accepted rather than incorrectly reporting it as broken.

The follow-up tests repository inspection and edits, but only on tiny synthetic examples, with one run per task and condition. It does not cover restructuring or generated-document handling, and it supplies no comparable token measurements. The full and shortened prompts both succeeded on these tasks, but that is insufficient to establish equivalent coverage across the full skill. The later real-repository comparison above also recommended keeping the full skill.
