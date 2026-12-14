# Benchmark evidence

The original Unity study's `runs.csv` and `pairs.csv` are curated extracts of local workflow reports. They contain 24 counted pairs across five completed batches. Each pair contains a dry and a Scene Context conversation for the same questions. Both passed every required check and the benchmark validated the pair. These files publish project aliases, snapshot labels, descriptive workflow labels, artifact hashes, and measured counts. Raw answers, Unity files, private scenario packs, and transcript contents stay in the original local artifacts.

The later [Documentation comparison](../documentation-real-repository-comparison.md) and [saved callback comparison](../unity-saved-callback-comparison.md) have separate per-run CSVs. They use different tasks and quality checks and include runs that missed checks; their totals are not part of the 24 pairs described below. Candidate prompts and synthetic fixture generators support the linked pilot reports.

Run each fixture generator from its own empty scratch directory. It creates a `runs` directory and refuses to run if that directory already exists.

- [runs.csv](runs.csv) identifies each batch and its configuration. The `project_snapshot` column replaces `project_revision` with a stable label for each tested checkout. See the [study environment](../methodology.md#environment) for the mapping between batches and snapshots. `repeats_per_workflow` is the configured repetition count. Use `pairs.csv` for the actual published sample size.
- [pairs.csv](pairs.csv) contains one row per counted pair, identified by `run`, `workflow`, and `repeat`. Join `run` to `runs.csv`.

The [README chart](../live-input.svg) uses `project-a-holdout`, `project-b-cross` and `project-b-fresh` from `pairs.csv`. Sum `dry_input` and `skill_input` separately by run. Each bar spans one SVG unit per 4,000 tokens, rounded to the nearest unit. Calculate percentages from the unrounded totals.

## Column definitions

| Columns | Meaning |
| --- | --- |
| `turns_per_arm`, `checks_per_arm` | Measured turns and required structured facts in the pair for either arm. |
| `dry_checks_passed`, `skill_checks_passed` | Required facts the dry and treatment conversations passed. |
| `dry_input`, `skill_input` | Total input tokens across the three measured turns, including cached input. |
| `dry_cached_input`, `skill_cached_input` | Cached subset of the input totals. Subtract this to calculate uncached input. |
| `dry_output`, `skill_output` | Model output tokens across the three measured turns. |
| Fields ending in `_commands`, `_tool_output_bytes`, `_worker_ms` | Observed commands, UTF-8 tool-output bytes, and worker elapsed milliseconds. Worker time covers the worker processes and excludes preparation and grading. |
| `editor_computed`, `editor_reused` | Eligible treatment responses computed by the live Editor or reused by that same session. Status checks are outside these counts. |

## Recompute the results

1. Group rows by `run`. Use `run` and `workflow` for the per-workflow breakdown.
2. Count rows and sum `dry_input` and `skill_input` independently. Calculate aggregate savings as `100 × (dry sum − skill sum) / dry sum`.
3. Calculate that same percentage for each pair and take the median of the row percentages for median savings.
4. Sum the passed checks in each arm and divide by the sum of `checks_per_arm` for that arm's published accuracy.

For example, the six `project-b-cross` rows sum to 1,553,378 dry input tokens and 674,018 treatment input tokens. The difference is 879,360 inputs, or 56.6095% of the dry total. Both arms passed 51 of 51 required checks in those rows.

## Secondary measurements

Each cell shows dry control / Scene Context for the same counted pairs used in the main results.

| Batch | Uncached input tokens | Shell commands | Tool-output bytes |
| --- | ---: | ---: | ---: |
| Project A, initial live implementation | 334,325 / 390,778 | 30 / 62 | 1,462,582 / 246,356 |
| Project A, compact queries on frozen questions | 472,329 / 347,588 | 50 / 48 | 1,994,895 / 153,177 |
| Project A, held-out questions | 572,237 / 331,090 | 45 / 32 | 1,933,070 / 69,887 |
| Project B, cross-project validation | 418,786 / 325,090 | 62 / 28 | 510,367 / 52,033 |
| Project B, fresh Editor session | 142,364 / 100,654 | 14 / 13 | 136,175 / 36,166 |

The initial Project A batch had fewer tool-output bytes and higher model input in treatment. A short tool result can accumulate with earlier context over multiple requests. This is why the headline comparison uses reported model input.

## Audit boundary

`source_report_sha256` identifies the original `report.json`, and `reviewed_pack_sha256` identifies the reviewed `scenarios.json`. An authorized reviewer with the originals can match their hashes and compare these rows with the report's `pairs` and its corresponding conversations. The CSVs let every reader verify the published arithmetic. An independent replication requires a new reviewed pack and fresh measurements on an accessible project.
