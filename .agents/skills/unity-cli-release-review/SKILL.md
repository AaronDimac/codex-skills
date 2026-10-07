---
name: unity-cli-release-review
description: Review a specific Unity CLI release or compare the latest official release with this repository's recorded review baseline before integrating changes into the Unity Scene Context plugin.
---

This is a repository development skill. It is outside the published plugin and installer payload.

Read [references/baseline.json](references/baseline.json) for the last reviewed release and evidence limits. Resolve the requested version, or the latest published release when unspecified, from official Unity sources. Compare intervening releases when the baseline is older; an already reviewed version can still have unverified operations. Do not interpret a reviewed feature as an experimentally verified operation.

Inspect `plugins/unity-scene-context/skills/unity-scene-context/`: the dependency JSON, CLI and bridge adapters in `scripts/`, skill instructions, CLI compatibility and request/serialized contracts. Read the relevant `tests/unity-cli-*.ps1`, client and serialized/VCS suites, installer fixtures, and pinned toolchain. Compare supported operations and response assumptions, not just command names.

Use official [release notes](https://docs.unity.com/en-us/unity-cli/release-notes), release announcements on Unity Discussions, and [Unity CLI skill sources](https://github.com/Unity-Technologies/skills/tree/main/skills/unity-cli). Record source URLs, publication/retrieval dates and Git commit revisions. The skill tree can lag the binary: use read-only `unity skill show --path <file>` and `unity changelog --target <version>` when an explicitly supplied binary is available, recording its version and SHA-256. Never run self-update as part of a review.

Deliver a linked report with separate breaking changes, relevant improvements, already-supported behavior, and unrelated changes. For each relevant item identify the affected adapter or contract, proposed observable tests, integration disposition, and evidence status (documented, fixture-tested, or experimentally verified against a named binary). Include unresolved schema questions and live scenarios that could not be verified. Exclude MCP and `unity setup codex` from integration scope.

Ordinary reviews are read-only. Do not change binaries, dependency targets, source files, or the baseline automatically. Write a report only to a user-requested destination or a temporary directory. Baseline updates require an explicit integration task and completed validation; preserve the distinction between reviewed features and verified operations.

For an authorized integration, follow `AGENTS.md`: update instructions and runtime contracts together, run both skill validators and the plugin validator, isolated installer fixtures, the shared PowerShell 7.6.6 regression runner, and `git diff --check`. Use isolated, hash-verified binaries and disposable VCS fixtures. Never open an Editor or install Pipeline automatically. Record live validation limits. Do not add workflows or monitoring.

The optional manual benchmark is `tests/unity-cli-benchmark.py --cli <absolute-executable>`. Add `--project <absolute-project> --editor` only for an already-connected idle Editor. It compares process launches with documented `unity shell --protocol ndjson`, including startup/shutdown; `serve` is unverified for these operations. Results belong outside installed payloads. A benchmark does not authorize shipping a persistent transport.
