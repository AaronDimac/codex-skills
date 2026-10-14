# Unity Scene Context

Unity Scene Context provides read-only Unity inspection with compact semantic JSON, so agents can answer questions about objects, components, and references without loading entire scenes or prefabs into their context.

- Query the live Inspector through a local Editor exporter.
- Inspect saved, staged, and historical `.unity`, `.prefab`, and text-serialized `.asset` files under `Assets/`.
- Compare assets and summarize project-scoped commit candidates; automatic selection prefers staged changes.
- Explain three-way conflicts without applying resolutions.

Local processes parse and aggregate the data. Default output is bounded to 16 KiB and includes provenance, coverage, and omissions. See the [serialized analysis contract](skills/unity-scene-context/references/serialized-analysis-contract.md) for details.

Jump to [requirements](#requirements), [installation](#installation), [verification and usage](#verify-and-use), [updates and removal](#update-customization-and-removal), or the [complete parameter reference](#parameter-reference).

## Requirements

Installation and runtime helpers support **native Windows with PowerShell 7.6+ (Core edition)**. Windows PowerShell 5.1 is unsupported since version 4.0; reinstall older portable skill copies to obtain current helpers.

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
$skillDirectory = '<installed-skill>\scripts'
$unityProjectRoot = 'C:\src\my-game'
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\invoke-unity-asset-context.ps1" `
  -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity'
$queryPath = (New-TemporaryFile).FullName
try {
  # Replace the placeholder with the component fileID returned by discovery.
  @'
{"identities":["<fileID-from-discovery>"],"projections":["references","events"]}
'@ | Set-Content -LiteralPath $queryPath -Encoding utf8NoBOM
  pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "$skillDirectory\invoke-unity-asset-context.ps1" `
    -UnityProjectRoot $unityProjectRoot -AssetPath 'Assets/Main.unity' -QueryJsonPath $queryPath
}
finally { Remove-Item -LiteralPath $queryPath -Force -ErrorAction SilentlyContinue }
```

The first call discovers saved objects; the focused follow-up reads selected authored references and events. Git is needed only when selecting staged or historical sources or using Git comparison, summary, and conflict helpers. For live Editor state, install the exporter and keep the intended project open; the exporter works without Unity CLI or Pipeline.

Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode are the tested clients. `Agents` is the interoperable directory target. WSL, cloud-only agents, and remote agents without local Windows Editor access support skill-only installation at most, not Unity setup or queries.

## Installation

Choose one route below. All repository-relative commands assume your terminal is in the root of this cloned skills repository.

Two paths have different purposes:

- **`RepoRoot`**: the target repository in which a workspace skill is installed. In GitHub Desktop, right-click its repository name and choose **Copy repo path**.
- **`UnityProjectRoot`**: the project folder directly containing `Assets`, `Packages`, and `ProjectSettings`. It may be nested inside `RepoRoot`. In Unity Hub, choose **Show in Explorer** and copy the highlighted project's path; the Explorer breadcrumb may identify only its parent folder.

Use absolute paths in the examples, replacing the illustrative `C:\src\...` values with your own. A legacy project without `Packages` requires the explicit `-AllowLegacyProjectRoot` override.

### Codex marketplace plus project setup

Follow the [marketplace installation instructions](../../README.md#install-through-the-codex-marketplace), then install the exporter from this checkout:

```powershell
& '.\plugins\unity-scene-context\skills\unity-scene-context\scripts\install-project.ps1' `
  -UnityProjectRoot 'C:\src\my-game\UnityProject'
```

The same canonical installer is available at `<installed-skill>\scripts\install-project.ps1` after installation. Marketplace installation supplies the agent instructions; project setup supplies the live Editor exporter. Start a new Codex thread after installing or updating the plugin.

### Combined portable skill and project installation

Install a workspace skill and set up an explicitly selected Unity project:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot 'C:\src\my-game' `
  -SetupProject `
  -UnityProjectRoot 'C:\src\my-game\UnityProject'
```

For discovery of a nested project, replace `-UnityProjectRoot` with `-StartPath`:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot 'C:\src\my-game' `
  -SetupProject `
  -StartPath 'C:\src\my-game'
```

The two root-selection options are mutually exclusive. Without an explicit project root, the search starts from `StartPath`, otherwise workspace `RepoRoot`, otherwise the current directory. It checks ancestors and searches descendants through `SearchDepth` (default 6), skipping generated directories and descendant reparse points. Exactly one matching project is required; if several are found, pass `-UnityProjectRoot`.

Skill and exporter customization checks run before installation writes. Add `-WhatIf` to preview the combined operation without installing files or packages.

### Skill-only installation

Omit `-SetupProject` and project-specific options. For example, install for Gemini CLI across projects:

```powershell
.\scripts\install-agent-skill.ps1 -Name unity-scene-context -Provider Gemini -Scope User
```

Use `-Provider Agents` for the shared interoperable location. Workspace installs require `-Scope Workspace -RepoRoot '<repository-path>'`. Provider-native `gh skill install` is another skill-only route.

### Provider destinations

Paths below are skill parent directories; each installation adds `unity-scene-context/`.

| Provider value | User | Workspace, relative to `RepoRoot` |
| --- | --- | --- |
| `Codex` | `~/.agents/skills/` | `.agents/skills/` |
| `Claude` | `~/.claude/skills/` | `.claude/skills/` |
| `Gemini` | `~/.gemini/skills/` | `.gemini/skills/` |
| `Copilot` | `~/.copilot/skills/` | `.github/skills/` |
| `Cursor` | `~/.cursor/skills/` | `.cursor/skills/` |
| `OpenCode` | `~/.config/opencode/skills/` | `.opencode/skills/` |
| `Agents` | `~/.agents/skills/` | `.agents/skills/` |

`All` creates one shared `Agents` copy for Codex, Gemini, Copilot, Cursor, and OpenCode, plus one Claude copy. It does not create every branded directory. Use individual provider values when you want those directories.

### Optional Unity CLI and Pipeline

Neither dependency is installed automatically. The combined installer can install the recommended user-global Unity CLI by adding `-InstallUnityCli`. A compatible or probe-eligible CLI is retained unless `-ReplaceUnityCli` is also supplied; replacement requires both switches. `-UnityCliPath` selects an existing executable.

At version 4.2.1, CLI contract 3 tests beta.9, beta.11, beta.12, and beta.13, and targets beta.13 for installation. Newer releases are probed per supported operation; unavailable or invalid responses fall back to offline exact identities where supported. CLI comparisons use exact snapshots and disposable Git objects without changing refs, permanent objects, the index, or authored files. The Editor schema remains 3.0, but 4.2.1 updates exporter readiness handling: rerun `<installed-skill>\scripts\install-project.ps1 -UnityProjectRoot <project-root>` to update the exporter. Differing customized managed files remain protected; use `-Force` only when you intend to replace them. See [CLI compatibility and recovery](skills/unity-scene-context/references/cli-compatibility.md).

For optional Pipeline installation in Unity 6+, add `-InstallUnityPipeline` to the combined setup command or run the canonical project installer:

```powershell
& '.\plugins\unity-scene-context\skills\unity-scene-context\scripts\install-project.ps1' `
  -UnityProjectRoot 'C:\src\my-game\UnityProject' `
  -InstallUnityPipeline
```

An existing Pipeline dependency, including Git/local dependencies, is retained unless `-ReplaceUnityPipeline` is supplied. Add `-UnityPipelineVersion '0.8.0-exp.1'` to request an exact version; omit it to resolve latest when installing. `-Force` does not authorize CLI or package replacement.

Pipeline installation changes `Packages/manifest.json` and may trigger lockfile updates, package downloads, compilation, and domain reloads. These changes remain visible to Git. Optional Pipeline failures warn while core exporter installation succeeds; installation does not imply package activation. `-WhatIf` performs no package changes or network requests. Focus an already-open Editor to refresh packages. See the [optional package installation contract](skills/unity-scene-context/references/cli-compatibility.md#explicit-optional-package-installation).

## Verify and use

Project setup places exporter code under `Assets/Editor/AgentContext/`. Requests, responses, readiness, locks, results, and the artifact manifest live under `Library/AgentContext/`. The old project-root `AgentContext/` directory is left untouched and is no longer read.

Keep Unity open and focus its window after setup. The exporter writes schema-3 `Library/AgentContext/exporter-ready.json`; the installer waits up to 90 seconds by default and attempts `editorStatus` when readiness is detected. A closed Editor or readiness timeout produces an **installed, activation pending** warning. Focus Unity and retry the status preflight; reinstalling is not normally necessary.

Pipeline provides readiness and bounded console diagnostics. The exporter remains the authority for live freshness. Identified blocking dialogs stop readiness waits and bridge retries; resolve the dialog, then make a fresh request through the exporter status barrier. See [troubleshooting](skills/unity-scene-context/references/troubleshooting.md).

Ask your agent to inspect scene wiring, compare prefabs, summarize staged changes, or explain a conflicted asset. The skill's `scripts/` contains these saved-workflow entry points:

| Script | Purpose |
| --- | --- |
| `invoke-unity-asset-context.ps1` | Compact saved asset discovery |
| `invoke-unity-vcs-diff.ps1` | Focused asset diffs |
| `invoke-unity-change-summary.ps1` | Commit facts; Auto prefers staged changes |
| `invoke-unity-conflict-context.ps1` | Conflict inventory and Git-stage analysis |

Runtime parameters and examples live in the [skill instructions](skills/unity-scene-context/SKILL.md), [request contract](skills/unity-scene-context/references/request-contract.md), [examples](skills/unity-scene-context/references/examples.md), and [serialized analysis contract](skills/unity-scene-context/references/serialized-analysis-contract.md).

## Update, customization, and removal

Update portable copies and the exporter by rerunning the same installation command against your updated checkout. The skill installer copies the complete skill directory and records managed paths and SHA-256 hashes. Differing destination files require `-Force`; unknown files and local additions are preserved. Use `-Force` only when intentionally replacing customized managed files. Legacy installation metadata is handled conservatively.

Workspace installation locally excludes its installed skill directory. Project setup excludes the exporter, relevant Unity metadata, and `Library/AgentContext/`. Both use Git's resolved local exclude file, including worktrees and submodules, without editing shared `.gitignore` or hiding unrelated `.agents` content. Non-Git projects install with a warning that no local excludes were added. See [contributor guidance](../../CONTRIBUTING.md#local-customization) for sharing customizations.

To remove portable workspace copies:

```powershell
.\scripts\uninstall-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot 'C:\src\my-game'
```

Use the provider and scope used during installation; `All` does not remove individually installed branded copies. This script manages portable copies, not the Codex marketplace plugin registration.

Add `-RemoveProjectSetup -UnityProjectRoot 'C:\src\my-game\UnityProject'` to remove recorded exporter files. Add `-RemoveGeneratedContext` only when you intend to recursively delete **all** of `Library/AgentContext/`, including unknown or customized content there. Remove the exporter before deleting that directory if you want to use its installation metadata for cleanup.

Without generated-context removal, uninstall preserves unrecorded files and customized managed files; `-Force` permits removal of customized recorded files, not arbitrary unrecorded files. It removes installation metadata and only Git exclusions recorded as installer-added in that metadata. Missing metadata means managed files are not removed. Preview removal with `-WhatIf` and supply project selection up front: skill removal runs before project cleanup validation. Project cleanup does not uninstall the global CLI or Pipeline package.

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
| `-UnityCliPath` | **Optional** | Omitted: discover `unity.exe` on PATH | Selects an existing executable; multiple PATH matches require an explicit path. Forwarded to project setup when resolved. |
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
