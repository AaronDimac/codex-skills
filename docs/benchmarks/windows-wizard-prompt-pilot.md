# Windows wizard prompt pilot

On December 10, 2026, we compared the existing Windows wizard skill (SHA-256 `2E8A3EE9BC9C1A5D0CCA576A74223CAA5835D5F06129ECA230FAC417B0B5CDE2`) with a [short conditional candidate](evidence/windows-wizard-prompt-candidate.md) (SHA-256 `EF15F5F386F7AFFAFF534AC5EAF59D3B29B8ABEAEEF807EE611835A7F392B621`). The [fixture generator](https://github.com/AaronDimac/codex-skills/blob/main/docs/benchmarks/evidence/windows-wizard-prompt-fixtures.py) contains the two synthetic reviews: recovery after a partially successful install, and navigation with a destination approval requirement.

Each condition received the same task and complete fixture text inline. Fresh Codex CLI 0.172.0 sessions ran sequentially, reversing the condition order for the second task. The CLI used its default model; its identifier was not captured. Workers were instructed not to use tools. The candidate and baseline both identified the seeded recovery, duplicate-start, destination-preservation, and approval issues, and both disclosed that UI and runtime behavior were unverified. This was a manual assessment, with one run per task and condition.

| Measure across two runs | Baseline | Candidate |
| --- | ---: | ---: |
| Reviews meeting the task checks | 2/2 | 2/2 |
| Total input tokens | 34,176 | 33,486 |
| Cached input tokens | 22,784 | 22,784 |
| Output tokens | 660 | 663 |
| Total elapsed time | 18.5 s | 18.2 s |

The candidate used 2.0% fewer total input tokens in this tiny sample. The difference is too small and the scenarios too limited to establish an advantage: no worker navigated a repository, loaded the linked references, changed a wizard, or exercised accessibility and recovery in a running app. The existing skill remains unchanged pending evidence that a narrower workflow preserves those behaviors on realistic tasks.
