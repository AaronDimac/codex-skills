# CLI compatibility and recovery

On macOS/Linux, provide an existing CLI through PATH (`unity`) or `-UnityCliPath`; automatic CLI installation and replacement remain Windows-only and fail at preflight there. Existing-CLI diagnostics and explicitly requested Pipeline setup are portable but experimental alongside live Editor support. Windows discovery uses `unity.exe`.

CLI dependency contract `3` recommends beta.13 for explicit installation and tests beta.9, beta.11, beta.12, and beta.13. Its legacy `requiredVersion` field denotes the installation target, not an exact runtime requirement. Valid SemVer releases newer than that target, including future major releases, are `newerUntested` and eligible for operation probing. Untested older or malformed versions are `unsupported`; an absent CLI is `unavailable`. Installation records classification and `unityCliOperationsValidated: false`: installing a skill does not validate runtime responses.

Only contract-declared operations are eligible. Machine discovery and exact help/flag probes establish availability; each actual response establishes compatibility. Operation states distinguish `available`, `validated`, `unsupported`, `incompatible`, and `failed`. Added response fields are ignored. Missing collections, false success, malformed identities, contradictory paired mappings, or invalid truncation flags reject CLI attribution and preserve offline exact analysis. `blockedOperations` supports targeted version/operation exclusions. New commands are never adopted automatically. CLI notifications are returned as supplemental metadata; agents should surface them without executing remediation.

## Live recovery

Pipeline is optional. Diagnostics and recovery never install it. Healthy queries do not invoke the CLI. One-shot and session helpers accept `-UnityCliPath`, `-DisableCliRecovery`, and `-CliRecoveryTimeoutSeconds` (default 30, range 1–60). One recovery allowance is shared across a session, including token refresh. Initial status timeouts and explicit compiling/updating/unavailable responses may trigger bounded CLI diagnostics, one fresh exporter status barrier, and one retry. Missing CLI/Pipeline retains bridge-only recovery. Missing exporter files, unsupported schema/operations, malformed queries, Play mode, supplied status tokens, skipped barriers, and artifact maintenance do not trigger recovery.

A timed-out non-status query is never resubmitted: its execution outcome is unknown. Diagnostics may accompany the failure. CLI status cannot replace exporter capabilities, freshness tokens, or idle-state checks. Match normalized project paths exactly, verify the expected PID, exclude virtual players, and revalidate identity after waiting; CLI status's own project filter uses substring matching. A negative process/CLI visibility check is inconclusive, and its underlying errors remain visible.

## Windows wizard setup policy

Installer 0.2.0 offers Recommended Setup with the live exporter, Unity CLI and Pipeline enabled. Advanced Setup can omit optional components without uninstalling existing software. Terminal opt-in switches below retain their behavior.

The wizard updates older vendor/registry installations to the bundled reviewed targets: CLI beta.13 and Pipeline `0.8.0-exp.1`. Current healthy installations are kept without installation commands or file rewrites. Newer CLI releases retain contract 3 runtime probing. Newer and Git/local Pipeline dependencies are preserved with unverified compatibility; Advanced Setup can request the reviewed registry package with explicit replacement approval. Undetectable components require correction rather than automatic replacement. CLI installation remains user-global; an external CLI location requires external update or selection of a supported executable.

The Pipeline target was qualified with CLI beta.13 and Unity `6000.0.67f1`: exact package installation, unchanged manifest on repetition, resolved lockfile version, exact-project Pipeline readiness and exporter status. Other Editor versions still require release acceptance checks. Package declarations, resolution and live activation are distinct states. Closed Editors report activation pending. External installation/package changes have no automatic rollback, and uncertain outcomes must be reconciled before retrying.

## Explicit optional package installation

Both the portable installer (with `-Name unity-scene-context -SetupProject`) and installed `scripts/install-project.ps1` accept `-InstallUnityPipeline`, `-ReplaceUnityPipeline`, `-UnityPipelineVersion`, and `-UnityCliPath`. Installation adds the registry's latest `com.unity.pipeline` when absent. Existing versions and custom Git/local dependencies are retained unless replacement is explicit, including when a different version is requested. `-Force` applies to managed skill/exporter files only. Replacement and exact-version options require the installation switch; omit the version option for latest. CLI installation remains a separate portable `-InstallUnityCli` opt-in.

The install-only `pipelineInstallation` dependency contract is separate from runtime `operations` and does not expand the Editor command allowlist. Exact CLI help/flags are checked before invocation. Installation uses noninteractive JSON output, an explicit project path, a 120-second process deadline, and a 1-MiB limit per output stream. Failures warn and leave core setup usable. An unknown outcome is never retried automatically: inspect the manifest and Package Manager first. `-WhatIf` makes no network requests or package/metadata writes.

The CLI changes `Packages/manifest.json`; Unity may update `Packages/packages-lock.json`, download packages into its caches, compile, and reload the domain. Package files remain visible to source control and are not locally excluded by this installer. Installation metadata under `Library/AgentContext` records the requested target, previous and observed dependencies, outcome, and activation as unverified. It does not claim a loaded version. Uninstalling Scene Context leaves Pipeline installed.

An already-open Editor may need focus to refresh the manifest. Installation does not launch/restart Unity, force refreshes, or save scenes. Focus Unity and retry diagnostics if activation is pending. Pipeline enables the current readiness and bounded console diagnostics; ordinary scene queries still use the exporter and its fresh status barrier. The package exposes additional CLI capabilities, but this integration does not automatically use them.

## Explicit diagnostics

Beta.13 reports `STATUS_BLOCKED_BY_DIALOG` and optional instance `blockedBy` dialog level/title. Diagnostics retain up to 16 `statusErrors` code/message records (128/512 characters), alongside string `errors`; `blockedBy` is nullable with bounded, individually validated fields. Only a unique exact-project main Editor with the expected positive PID can establish `errorCategory: editor_blocked_by_dialog`. Contradictory success/error envelopes never establish readiness. Missing or malformed details leave the dialog title unknown.

An identified dialog skips readiness waiting and bridge retries in explicit, one-shot, and session diagnostics. Resolve the named dialog in the Editor, then make a fresh request: the normal exporter status barrier runs again. No dialog is dismissed automatically. A non-status query timeout retains `response_timeout` with supplemental dialog diagnostics and is never resubmitted. Editor schema remains `3.0`.

`get-agent-context-diagnostics.ps1` keeps its existing local-only default. `-Probe` requests one fresh bridge status with automatic recovery disabled; a transient probe failure adds CLI diagnostics. Additional switches:

- `-IncludeCli`: inspect CLI compatibility, Pipeline visibility, and console counts when available.
- `-WaitUntilReady`: include CLI diagnostics and use supported `status --until-ready` within the shared deadline.
- `-ReadConsoleErrors`: include CLI diagnostics and read at most 20 error entries; never clear the Console.
- `-CommandSearch <pattern>`: include CLI diagnostics and return at most 50 command/plugin search results. Patterns are limited to 128 characters. Use `commands --grep` where available, otherwise filter the legacy manifest locally. Search results do not authorize execution or installation.
- `-UnityCliPath` and `-CliRecoveryTimeoutSeconds`: select the binary and diagnostic budget explicitly.

Editor discovery uses explicit filtered full listings, avoiding beta.12's default tag index. Only `console_status` and `console` are executable Editor diagnostics, with explicit project targeting and invocation labels. Parameter names and responses must match the supported contract. Console output preserves buffer counts, compilation state, sample age, and dropped/reset indicators; a null ground-truth sample is unknown. Counts are supplemental evidence, never proof of exporter health. Error reads are explicit; automatic recovery uses counts only.

The console contract was checked against official Pipeline `0.8.0-exp.1` sources: `Runtime/Commands/ConsoleCommand.cs`, `Runtime/Models/ConsoleLogResponse.cs`, and `Runtime/Models/ConsoleGroundTruth.cs`. See the [official package registry](https://packages.unity.com/com.unity.pipeline) and [CLI release notes](https://docs.unity.com/en-us/unity-cli/release-notes). Older or changed console schemas are rejected without blocking the exporter bridge.

CLI diagnostic streams are bounded to 1 MiB each, with a 16 KiB compact CLI result. Oversized results remove console/search payloads and explicitly report truncation. Process deadlines cover discovery and execution, terminate the launched CLI on exhaustion, and preserve timeout/output-budget errors. Successful recovery summaries include original failure, diagnostic outcome, and duration; failed recovery retains the original error and supplemental diagnostics. All context queries remain read-only.
