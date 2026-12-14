# Unity Scene Context

Unity Scene Context provides read-only Unity inspection with compact semantic JSON, so agents can answer questions about objects, components, and references without loading entire scenes or prefabs into their context.

- Query the live Inspector through a local Editor exporter, including a named object's callback wiring and immediate prefab source.
- Inspect saved, staged, and historical `.unity`, `.prefab`, and text-serialized `.asset` files under `Assets/`.
- Compare assets and summarize project-scoped commit candidates; automatic selection prefers staged changes.
- Explain three-way conflicts without applying resolutions.

Saved analysis runs locally and reports provenance, coverage, and omissions. Its default output budget is 16 KiB for general queries and 4 KiB for focused callback and prefab-source queries. See the [serialized analysis contract](skills/unity-scene-context/references/serialized-analysis-contract.md).

Jump to [requirements](#requirements), [installation](#installation), [verification and usage](#verify-and-use), [updates and removal](#update-customization-and-removal), or the [complete parameter reference](#parameter-reference).

## How Unity Scene Context works

The skill gives an agent two ways to inspect a project. For saved assets, PowerShell helpers read Unity's text serialization and return focused facts about objects, components, and references. Git supplies staged or historical content when requested. For live questions, the project exporter reads the open Editor and writes compact responses under `Library/AgentContext/`. That route can see Inspector state that has yet to be saved to disk.

**Unity CLI** supplements those paths. Its version-control commands can add evidence to a saved review, such as resolving an external asset reference. For live queries, the skill can use the CLI to diagnose an Editor that is compiling, updating, or slow to respond. The exporter remains the source of live scene and Inspector facts.

**Unity Pipeline** (`com.unity.pipeline`) runs inside the Unity project and lets the CLI query the Editor's readiness and console on the local machine. Pipeline is installed per project and requires Unity 6 or later. The CLI installation is shared across projects for the current Windows user.

**Recommended Setup** enables the exporter, CLI, and Pipeline together so live inspection has readiness and console diagnostics available when needed. Both setup modes use the latest stable dependency versions supported by the installer for the components they manage. Choose **Advanced Setup** for saved-asset workflows, exporter-only inspection, or a project where you want to omit Pipeline. See the [installer setup and review instructions](../../tools/installer/README.md#download-and-use) and [CLI compatibility and recovery](skills/unity-scene-context/references/cli-compatibility.md).

## Requirements

Installation and runtime helpers require **PowerShell 7.6+ (Core edition)**. Install PowerShell separately on macOS/Linux and invoke commands with `pwsh`. Windows PowerShell 5.1 is unsupported; reinstall older portable copies to obtain current helpers.

| Platform | Saved asset workflows | Project setup and live queries | Desktop wizard / automatic CLI installation |
| --- | --- | --- | --- |
| Windows x64 | Supported | Supported | Supported |
| Linux x64 | Supported; Ubuntu 24.04 CI target | Experimental | Windows-only |
| macOS ARM64 | Supported; macOS 15 CI target | Experimental | Windows-only |

Other architectures are unverified. macOS/Linux live support awaits native Unity smoke tests; simulated bridge tests do not establish Editor compatibility. Saved workflows need no additional .NET SDK.

Saved asset workflows run without a Unity Editor, exporter, Unity CLI, or Pipeline. Working-tree inspection also works in non-Git projects; staged, historical, diff, change-summary, and conflict workflows require Git. Live queries require an open local Unity Editor with the exporter installed and activated, but do not require Unity CLI or Pipeline. The API baseline is Unity 2019.4 LTS, but the exporter has only been demonstrated on Unity 6; other versions are best-effort. UnityEvent extraction uses internal serialized property names and degrades to warnings if they differ.

| Workflow | Required | Unity CLI / Pipeline |
| --- | --- | --- |
| Inspect saved working-tree scenes, prefabs, or text assets | PowerShell 7.6+ and the skill | Not required; Git is optional |
| Read staged or historical bytes; compare changes; summarize or inspect conflicts | PowerShell 7.6+, the skill, and a Git repository | Not required |
| Inspect live Editor objects, references, or events | Open local Unity Editor and installed, activated exporter | Not required |
| Use CLI-assisted failure diagnostics or recovery | Unity CLI | Optional; bridge-only recovery remains available |
| Read Pipeline readiness and console diagnostics | Unity CLI and the project's Pipeline package | Optional enhancement |

### Quick start without Unity CLI or Pipeline

For saved assets, no Unity Editor or project exporter setup is needed:

```powershell
$skillDirectory = '<installed-skill>/scripts'
$unityProjectRoot = '<absolute-project-path>'
pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/invoke-unity-asset-context.ps1" `
  -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity'
$queryPath = (New-TemporaryFile).FullName
try {
  # Replace the placeholder with the component fileID returned by discovery.
  @'
{"identities":["<fileID-from-discovery>"],"projections":["references","events"]}
'@ | Set-Content -LiteralPath $queryPath -Encoding utf8NoBOM
  pwsh -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory/invoke-unity-asset-context.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity' -QueryJsonPath $queryPath
}
finally { Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue }
```

The first call discovers saved objects; the focused follow-up reads selected authored references and events. Git is needed only when selecting staged or historical sources or using Git comparison, summary, and conflict helpers. For live Editor state, install the exporter and keep the intended project open; the exporter works without Unity CLI or Pipeline.

The portable installer supports destinations for Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. `Agents` is the interoperable directory target. These destination checks do not establish end-to-end behavior in every client version. Saved workflows require project files and, for VCS operations, local Git access. Live workflows require a native Editor on the same host. WSL-to-Windows and remote Editor bridges are unsupported.

## Installation

Choose one route below. All repository-relative commands assume your terminal is in the root of this cloned skills repository.

For client selection, general installation checks, and setup troubleshooting shared by all skills, use the [repository installation guide](../../docs/installation.md). The instructions below cover Unity project setup and its additional effects.

The recommended scope for Unity Scene Context is **Workspace**, keeping the skill available in the repository where you use it. Codex marketplace installs are user-scoped; choose a portable skill installation to follow this workspace recommendation.

Two paths have different purposes:

- **`RepoRoot`**: the target repository in which a workspace skill is installed. In GitHub Desktop, right-click its repository name and choose **Copy repo path**.
- **`UnityProjectRoot`**: the project folder directly containing `Assets`, `Packages`, and `ProjectSettings`. It may be nested inside `RepoRoot`. In Unity Hub, choose **Show in Explorer** and copy the highlighted project's path; the Explorer breadcrumb may identify only its parent folder.

Replace the path placeholders with absolute paths. In PowerShell, run `(Get-Location).Path` in the folder containing `Assets` and `ProjectSettings` to find the Unity project root. Run multiline examples in PowerShell on every platform. A legacy project without `Packages` requires the explicit `-AllowLegacyProjectRoot` override.

### Terminal menu

1. Open the [terminal installer](../../docs/installation.md#install-a-portable-skill) and select **unity-scene-context**. Choose your clients and scope. For **Workspace**, enter the repository where those clients should find the skill.
2. Review the detected Unity CLI or supply its executable path. On Windows, you can request installation of the version specified in the skill's dependency contract. Replacing a Unity CLI already installed in the user-profile destination requires approval. On macOS and Linux, install the Unity CLI separately if you want to use it.
3. Choose **Install skill only** for saved inspection or **Install the live Editor exporter** for live queries. For the exporter, enter the Unity project folder that contains `Assets`, `Packages`, and `ProjectSettings`. This folder may be inside the workspace you selected earlier.
4. For an eligible Unity 6+ project with a compatible CLI or a planned CLI install, the menu offers Pipeline setup. Choose the latest or enter an exact version. The menu keeps an existing dependency by default and asks for approval before replacing it. See [Optional Unity CLI and Pipeline](#optional-unity-cli-and-pipeline) for the effects on packages and agent clients.
5. Review and apply the batch. Start a new client session and, for live queries, follow [Verify and use](#verify-and-use) to check Editor activation.

### Codex marketplace plus project setup

Follow the [marketplace installation instructions](../../docs/installation.md#install-through-the-codex-marketplace), then install the exporter from this checkout:

```powershell
& './plugins/unity-scene-context/skills/unity-scene-context/scripts/install-project.ps1' `
  -UnityProjectRoot '<absolute-project-path>'
```

The same canonical installer is available at `<installed-skill>/scripts/install-project.ps1` after installation. Marketplace installation supplies the agent instructions; project setup supplies the live Editor exporter. Start a new Codex thread after installing or updating the plugin.

### Combined portable skill and project installation

Install a workspace skill and set up an explicitly selected Unity project:

```powershell
./scripts/install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot '<absolute-repository-path>' `
  -SetupProject `
  -UnityProjectRoot '<absolute-project-path>'
```

For discovery of a nested project, replace `-UnityProjectRoot` with `-StartPath`:

```powershell
./scripts/install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot '<absolute-repository-path>' `
  -SetupProject `
  -StartPath '<absolute-repository-path>'
```

The two root-selection options are mutually exclusive. Without an explicit project root, the search starts from `StartPath`, otherwise workspace `RepoRoot`, otherwise the current directory. It checks ancestors and searches descendants through `SearchDepth` (default 6), skipping generated directories and descendant reparse points. Exactly one matching project is required; if several are found, pass `-UnityProjectRoot`.

Skill and exporter customization checks run before installation writes. Add `-WhatIf` to preview the combined operation without installing files or packages.

### Skill-only installation

Omit `-SetupProject` and project-specific options. For example, install for Gemini CLI in one workspace:

```powershell
./scripts/install-agent-skill.ps1 -Name unity-scene-context -Provider Gemini -Scope Workspace -RepoRoot '<absolute-repository-path>'
```

Use `-Provider Agents` for the shared interoperable location. Workspace installs require `-Scope Workspace -RepoRoot '<repository-path>'`. Provider-native `gh skill install` is another skill-only route.

### Provider destinations

Provider destinations are skill parent directories; each installation adds `unity-scene-context/`.

See the canonical [provider destination table](../../docs/installation.md#provider-destinations). `All` installs the shared `Agents` copy plus a Claude copy; it does not create every branded directory.

### Optional Unity CLI and Pipeline

The Windows wizard enables both dependencies in Recommended Setup and exposes opt-outs in Advanced Setup; see the [installer guide](../../tools/installer/README.md). Terminal installations keep explicit opt-ins. On Windows, the combined installer can install the recommended user-global Unity CLI by adding `-InstallUnityCli`. On macOS/Linux, install the CLI separately and use PATH or `-UnityCliPath`; automatic installation/replacement switches fail before writes or downloads, including under `-WhatIf`. A compatible or probe-eligible CLI is retained unless `-ReplaceUnityCli` is also supplied; replacement requires both switches. `-UnityCliPath` selects an existing executable.

Automatic setup checks the downloaded Unity PowerShell installer against the SHA-256 in the [CLI dependency contract](skills/unity-scene-context/references/unity-cli-dependency.json) before executing it. If Unity updates the installer and the check fails, [install the CLI manually](https://docs.unity.com/en-us/unity-cli/use-unity-cli) and retry with the installed executable. Maintainers should review the new script before updating the pin.

Stable Unity CLI `1.3.0` is the install target. Tested beta releases remain eligible, and untested releases newer than beta.13 are probed per supported operation. Opt-in saved review features can resolve external reference paths, prioritize a branch review, or report static impact while preserving exact snapshot evidence. See [optional review evidence](skills/unity-scene-context/references/serialized-analysis-contract.md#optional-review-evidence) and [CLI compatibility](skills/unity-scene-context/references/cli-compatibility.md).

For optional Pipeline installation in Unity 6+, add `-InstallUnityPipeline` to the combined setup command or run the canonical project installer:

```powershell
& './plugins/unity-scene-context/skills/unity-scene-context/scripts/install-project.ps1' `
  -UnityProjectRoot '<absolute-project-path>' `
  -InstallUnityPipeline
```

An existing Pipeline dependency, including Git/local dependencies, is retained unless `-ReplaceUnityPipeline` is supplied. Add `-UnityPipelineVersion '1.1.0'` to request that exact version, or omit it to resolve latest. `-Force` applies to managed skill and exporter files.

Pipeline installation changes `Packages/manifest.json` and may trigger lockfile updates, package downloads, compilation, and domain reloads. Unity CLI can also install or update its `unity-pipeline` skill in agent clients. The installer uses `--no-skill` when the CLI exposes it, including in 1.1.0. Optional Pipeline failures warn while core setup continues. Focus an already-open Editor to refresh packages. See the [optional package installation contract](skills/unity-scene-context/references/cli-compatibility.md#explicit-optional-package-installation).

## Verify and use

Project setup places exporter code under `Assets/Editor/AgentContext/`. Requests, responses, readiness, locks and results live under `Library/AgentContext/`. Update the project exporter along with the skill to use the bounded live cache. Exporter 3.5.1 ignores old manifests and automatically retires temporary outputs during idle time. Use `-KeepArtifacts` for [inspections you need later](skills/unity-scene-context/references/request-contract.md#explicit-maintenance). The old project-root `AgentContext/` directory remains untouched.

Keep Unity open and focus its window after setup. The exporter writes schema-3 `Library/AgentContext/exporter-ready.json`; the installer waits up to 90 seconds by default and attempts `editorStatus` when readiness is detected. Setup checks that the running exporter matches the bundled version. If the Editor still has the old assembly loaded, use **Assets → Refresh** and wait for compilation before verifying again. A closed Editor or readiness timeout produces an **installed, activation pending** warning. Focus Unity and retry the status preflight; reinstalling is not normally necessary.

Pipeline provides readiness and bounded console diagnostics. The exporter remains the authority for live freshness. Identified blocking dialogs stop readiness waits and bridge retries; resolve the dialog, then make a fresh request through the exporter status barrier. See [troubleshooting](skills/unity-scene-context/references/troubleshooting.md).

For current Editor state, ask your agent to inspect a named object's callbacks or trace its immediate prefab source. The [live Editor workflow](skills/unity-scene-context/references/live-editor-workflow.md#query-workflows) shows how to run the compact helper. For saved, staged, or historical evidence, use these entry points in the skill's `scripts/` directory.

| Script | Purpose |
| --- | --- |
| `invoke-unity-asset-context.ps1` | Saved asset discovery, focused callbacks and prefab sources, and optional reference resolution |
| `invoke-unity-vcs-diff.ps1` | Focused asset diffs |
| `invoke-unity-change-summary.ps1` | Commit facts; Auto prefers staged changes |
| `invoke-unity-conflict-context.ps1` | Conflict inventory and Git-stage analysis |

Runtime parameters and examples live in the [skill instructions](skills/unity-scene-context/SKILL.md), [request contract](skills/unity-scene-context/references/request-contract.md), [examples](skills/unity-scene-context/references/examples.md), and [serialized analysis contract](skills/unity-scene-context/references/serialized-analysis-contract.md).

The Windows [benchmark guide](skills/unity-scene-context/references/benchmark.md) covers a three-turn comparison using reviewed saved or live Editor scenarios and a single-question benchmark using automatically selected saved facts. Measured runs consume normal Codex usage. The [published results](../../docs/benchmarks/README.md) cover live Editor comparisons on two Unity XR projects. For saved lookups, see the [comparison with raw search and Unity MCP](../../tools/scene-bench/project-results.md).

The separate [three-arm development lab](https://github.com/AaronDimac/codex-skills/blob/main/tools/scene-bench/README.md) compares raw shell access, official Unity MCP and the full skill. See the [project results](../../tools/scene-bench/project-results.md) and [synthetic results](../../tools/scene-bench/results.md). For duplicate names, parents and saved positions, use the [objectNames selector](skills/unity-scene-context/references/serialized-analysis-contract.md). For live local coordinates use `invoke-unity-live-evidence.ps1 -View Transform`. Its rounded values are suitable for inspection. Verify exact serialized values separately.

## Update, customization, and removal

Follow the [shared update and customization workflow](../../docs/installation.md#update-and-preserve-customizations) for portable copies. Rerun project setup to update the exporter too; use `-Force` only when intentionally replacing differing exporter files. Legacy installation metadata is handled conservatively.

Project setup excludes the exporter, relevant Unity metadata, and `Library/AgentContext/` through Git's resolved local exclude file, including worktrees and submodules. It does not edit shared `.gitignore`; non-Git projects receive a warning that no local excludes were added. See [contributor guidance](../../CONTRIBUTING.md#local-customization) for sharing customizations.

For skill-only removal, use the [shared removal guide](../../docs/installation.md#remove-portable-skills). To also remove recorded exporter files, the workspace removal command is:

```powershell
./scripts/uninstall-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot '<absolute-repository-path>' `
  -RemoveProjectSetup `
  -UnityProjectRoot '<absolute-project-path>' `
  -WhatIf
```

Review the preview and rerun without `-WhatIf` to apply. Add `-RemoveGeneratedContext` only when you intend to recursively delete **all** of `Library/AgentContext/`, including unknown or customized content there. Remove the exporter before deleting that directory if you want to use its installation metadata for cleanup.

Exporter cleanup uses the same recorded-file preservation rules as skill removal, including explicit `-Force` for customized recorded files. Supply project selection up front: skill removal runs before project cleanup validation. Project cleanup does not uninstall the global CLI or Pipeline package.

## Parameter reference

Switches default to off. `Optional` means a parameter can be omitted; dependencies still apply when it is supplied. The provider values for install/uninstall are `Codex`, `Claude`, `Gemini`, `Copilot`, `Cursor`, `OpenCode`, `Agents`, and `All`.

### Combined installer

Repository entry point: [`scripts/install-agent-skill.ps1`](../../scripts/install-agent-skill.ps1).

| Parameter | Requirement | Default / accepted values | Behavior and dependencies |
| --- | --- | --- | --- |
| `-Name` | **Required** | Lower-case, hyphenated skill name | Use `unity-scene-context`; must resolve to one published skill. |
| `-Provider` | **Required** | Provider values above | Selects skill destination(s). |
| `-Scope` | **Optional** | `User`; `User` or `Workspace` | User copies are available across projects. |
| `-RepoRoot` | **Conditionally required** | Existing repository path | Required with `Workspace`; also the default discovery base in that scope. |
| `-Force` | **Optional** | Switch | Allows replacement/removal of differing managed skill files and replacement of exporter files; does not replace CLI/packages. |
| `-InstallUnityCli` | **Optional** | Switch | Opts into global CLI installation when unavailable/unsupported, or explicit replacement. Does not require project setup. |
| `-ReplaceUnityCli` | **Optional** | Switch | Requires `-InstallUnityCli`; replaces a retained CLI if it differs from the target version. |
| `-InstallUnityPipeline` | **Optional** | Switch | Requires `-Name unity-scene-context -SetupProject`; optional Unity 6+ package installation. |
| `-ReplaceUnityPipeline` | **Optional** | Switch | Requires `-InstallUnityPipeline`; permits replacing an existing dependency. |
| `-UnityPipelineVersion` | **Optional** | Omitted: latest; exact SemVer when supplied | Requires `-InstallUnityPipeline`; an existing dependency is still retained without replacement opt-in. |
| `-UnityCliPath` | **Optional** | Omitted: discover `unity.exe` on Windows or `unity` elsewhere on PATH | Selects an existing executable; multiple PATH matches require an explicit path. Forwarded to project setup when resolved. |
| `-AllowLegacyProjectRoot` | **Optional** | Switch | Requires `-SetupProject`; permits a root without `Packages`. |
| `-SetupProject` | **Optional** | Switch | Installs the exporter as well as the skill. |
| `-UnityProjectRoot` | **Optional** | Existing project path | Requires `-SetupProject`; mutually exclusive with `-StartPath`. Bypasses discovery. |
| `-StartPath` | **Optional** | Workspace `RepoRoot`, otherwise current directory | Requires `-SetupProject`; base for discovery when no explicit project root is supplied. |
| `-SearchDepth` | **Optional** | `6`; integer `0..12` | Requires `-SetupProject`; limits descendant discovery, not the ancestor walk. |
| `-WaitForReadySeconds` | **Optional** | `90`; integer `1..600` | Requires `-SetupProject`; exporter readiness wait. |

### Canonical project installer

Entry point: [`skills/unity-scene-context/scripts/install-project.ps1`](skills/unity-scene-context/scripts/install-project.ps1), also available in the installed skill.

| Parameter | Requirement | Default / accepted values | Behavior and dependencies |
| --- | --- | --- | --- |
| `-UnityProjectRoot` | **Required** | Existing project path | Direct project root; no discovery or `RepoRoot` option. |
| `-Force` | **Optional** | Switch | Replaces differing exporter files; does not replace packages. |
| `-InstallUnityPipeline` | **Optional** | Switch | Requests optional Pipeline installation in Unity 6+. |
| `-ReplaceUnityPipeline` | **Optional** | Switch | Requires `-InstallUnityPipeline`; permits replacing an existing dependency. |
| `-UnityPipelineVersion` | **Optional** | Omitted: latest; exact SemVer when supplied | Requires `-InstallUnityPipeline`; existing dependencies are retained without replacement opt-in. |
| `-UnityCliPath` | **Optional** | Omitted: CLI discovery | Existing CLI for optional Pipeline installation; does not install the global CLI. |
| `-AllowLegacyProjectRoot` | **Optional** | Switch | Permits a project without `Packages`; `Assets` and `ProjectSettings` remain required. |
| `-WaitForReadySeconds` | **Optional** | `90`; integer `1..600` | Waits for exporter readiness after setup. |

### Compatibility wrapper

Checkout-only entry point: [`scripts/install-project.ps1`](scripts/install-project.ps1). Prefer the canonical installer for new commands.

| Parameter | Requirement | Default / accepted values | Behavior and dependencies |
| --- | --- | --- | --- |
| `-UnityProjectRoot` | **Required** | Existing project path | Forwarded to the canonical installer; no discovery. |
| `-Force` | **Optional** | Switch | Forwarded exporter overwrite opt-in. |
| `-InstallUnityCli` | **Optional** | Switch | **Warning-only**; directs users to the combined installer and never installs the CLI. |
| `-InstallUnityPipeline` | **Optional** | Switch | Forwarded optional Unity 6+ package installation. |
| `-ReplaceUnityPipeline` | **Optional** | Switch | Forwarded; requires `-InstallUnityPipeline`. |
| `-UnityPipelineVersion` | **Optional** | Omitted: latest; exact SemVer when supplied | Forwarded; requires `-InstallUnityPipeline`; replacement remains a separate opt-in. |
| `-UnityCliPath` | **Optional** | Omitted: CLI discovery | Forwarded existing executable selection. |
| `-AllowLegacyProjectRoot` | **Optional** | Switch | Forwarded permission to accept a project without `Packages`. |
| `-WaitForReadySeconds` | **Optional** | `90`; integer `1..600` | Forwarded exporter readiness wait. |

### Uninstaller

Repository entry point: [`scripts/uninstall-agent-skill.ps1`](../../scripts/uninstall-agent-skill.ps1).

| Parameter | Requirement | Default / accepted values | Behavior and dependencies |
| --- | --- | --- | --- |
| `-Name` | **Required** | Lower-case, hyphenated skill name | Use `unity-scene-context`. |
| `-Provider` | **Required** | Provider values above | Select the destination(s) originally installed. |
| `-Scope` | **Optional** | `User`; `User` or `Workspace` | Select the original install scope. |
| `-RepoRoot` | **Conditionally required** | Existing repository path | Required to locate `Workspace` skill copies; not an automatic project-discovery base. |
| `-Force` | **Optional** | Switch | Removes customized recorded skill/exporter files; unrecorded files outside generated-context removal remain untouched. |
| `-RemoveProjectSetup` | **Optional** | Switch | Removes recorded exporter files using project installation metadata. Requires a project selector below. |
| `-RemoveGeneratedContext` | **Optional** | Switch | Recursively deletes all `Library/AgentContext/`; requires a project selector. Refuses a reparse-point context directory. |
| `-UnityProjectRoot` | **Conditionally required** | Existing project path | Required for either project-removal switch unless `-StartPath` is supplied; takes precedence if both are given. |
| `-StartPath` | **Conditionally required** | No default | Alternative project selector for removal; discovers a project only when no explicit root is supplied. No automatic fallback to `RepoRoot` or current directory. |
| `-SearchDepth` | **Optional** | `6`; integer `0..12` | Descendant discovery limit with `-StartPath`; ancestors are also checked. Discovery requires `Assets`, `Packages`, and `ProjectSettings`; there is no legacy override here. |

### Preview, confirmation, and common parameters

All four entry points declare PowerShell `SupportsShouldProcess`:

| Parameter | Requirement | Default | Behavior |
| --- | --- | --- | --- |
| `-WhatIf` | **Optional** | Off | Previews changes without applying them. Read-only validation and local CLI detection may still run. The wrapper forwards it to the canonical installer. |
| `-Confirm` | **Optional** | PowerShell preference | Requests confirmation at an entry point's `ShouldProcess` calls. The compatibility wrapper does not forward it to the child installer; use the canonical installer for confirmation prompts. Child-process prompts are not globally controlled by the parent's switch. |

These advanced scripts also accept standard PowerShell common parameters such as `-Verbose`, `-Debug`, and `-ErrorAction`. Their usual PowerShell meaning applies; scripts may set their own error preference internally. They are not additional Unity configuration options.
