# Agent Skills

An opt-in collection of portable [Agent Skills](https://agentskills.io/specification) maintained by AaronDimac. Each skill is self-contained and can also be distributed through a provider-specific adapter. Clone or fork this repository so every developer can customize their local workflow without changing a project repository or another developer's installation.

The tested core tier is Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. Other Agent Skills-compatible clients are best-effort. Skill discovery is portable across providers; the Unity runtime workflow itself remains Windows-only.

## Available plugins

### Unity Scene Context

Unity Scene Context 4.2.0 provides token-efficient, read-only live Inspector queries plus saved, staged, and historical `.unity`, `.prefab`, and text-serialized `.asset` inspection under `Assets/`. Local processes parse and aggregate data into bounded semantic JSON. It also summarizes project-scoped commit candidates and explains three-way conflicts without applying resolutions.

Saved workflows run without an Editor or CLI on native Windows with PowerShell 7.6+. CLI contract 3 tests beta.9, beta.11, beta.12, and beta.13; newer releases are probed per supported operation, with invalid or unavailable responses using offline exact identities. CLI comparisons use exact snapshots and disposable Git objects, leaving refs, permanent objects, index, and authored files unchanged. The installer targets beta.13 only with `-InstallUnityCli`. Compatible beta.9 is retained; add `-ReplaceUnityCli` to explicitly replace it. Editor schema 3.0 is unchanged and requires no reinstall.

Use `invoke-unity-asset-context.ps1` for compact saved discovery, `invoke-unity-vcs-diff.ps1` for focused diffs, `invoke-unity-change-summary.ps1` for commit facts (Auto prefers staged changes), or `invoke-unity-conflict-context.ps1` for conflict inventory and Git-stage analysis. All are under the skill's `scripts/`. Default output is at most 16 KiB, with provenance, coverage, and omissions. See the [serialized contract](plugins/unity-scene-context/skills/unity-scene-context/references/serialized-analysis-contract.md).

Unity Scene Context uses a Windows-only workflow because Unity Editor and its automation are best supported there. Its API baseline is Unity 2019.4 LTS, where `GlobalObjectId` and the required prefab APIs are available. This repository has only demonstrated the exporter on Unity 6; other versions should be treated as best-effort until verified. UnityEvent extraction is the most version-sensitive feature because it reads Unity's internal serialized property names. It degrades to warnings when those properties differ.

## Install through the Codex marketplace

Clone this repository, then register that local clone as a marketplace:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
codex.cmd plugin marketplace add <absolute-path-to-codex-skills>
codex.cmd plugin add unity-scene-context@codex-skills
```

Start a new Codex thread after installing or updating a plugin.

This is the native Codex distribution. The marketplace plugin is an adapter around the same portable skill that other providers install directly.

## Install the skill and configure a nested Unity project

The single provider-neutral command installs the skill and exporter. `RepoRoot` and `UnityProjectRoot` are deliberately separate absolute paths:

For the normal workspace install, include `-SetupProject` and `-StartPath` so the exporter is placed in the nested Unity project while the skill remains scoped to the repository:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot 'C:\src\wrapper-repository' `
  -SetupProject `
  -StartPath 'C:\src\wrapper-repository'
```

`-UnityProjectRoot` is mutually exclusive with `-StartPath`. Explicit roots win; otherwise the installer searches from `StartPath`, then workspace `RepoRoot`, then the current directory, through depth 6. It requires exactly one directory containing both `Assets` and `ProjectSettings`, skips generated directories and reparse points, and performs all preflight checks before writing. Use `-WhatIf` to preview the complete combined operation.

For optional Pipeline installation in a Unity 6+ project, add `-InstallUnityPipeline` to the combined command. An existing package version or Git/local dependency is retained unless you also pass `-ReplaceUnityPipeline`. Use `-UnityPipelineVersion '0.8.0-exp.1'` to request an exact version; omit it to resolve latest. `-Force` does not authorize package replacement. `-UnityCliPath` selects an existing CLI; global CLI installation requires the separate `-InstallUnityCli` opt-in.

The installed project installer supports the same package options:

```powershell
& '<installed-skill>\scripts\install-project.ps1' `
  -UnityProjectRoot '<path-to-the-Unity-project>' `
  -InstallUnityPipeline
```

Pipeline installation changes `Packages/manifest.json` and may cause Unity to update the lockfile, download packages, compile, and reload its domain. These package changes remain visible to Git. Optional failures warn while core installation succeeds. `-WhatIf` previews without package changes or network requests. Focus an already-open Editor to refresh packages; installation does not imply activation. Current Scene Context integration gains readiness and bounded console diagnostics; scene queries retain the exporter freshness barrier. See [the installation contract](plugins/unity-scene-context/skills/unity-scene-context/references/cli-compatibility.md#explicit-optional-package-installation).

For a skill-only install, omit `-SetupProject` (and all project-specific arguments). `gh skill install` remains a provider-native skill-only alternative. Supported providers are `Codex`, `Claude`, `Gemini`, `Copilot`, `Cursor`, `OpenCode`, `Agents`, and deduplicated `All`.

Provider-native user install, using Gemini CLI as an example:

```powershell
.\scripts\install-agent-skill.ps1 -Name unity-scene-context -Provider Gemini -Scope User
```

The interoperable `Agents` target installs to the shared Agent Skills location:

```powershell
.\scripts\install-agent-skill.ps1 -Name unity-scene-context -Provider Agents -Scope User
```

Supported targets are `Codex`, `Claude`, `Gemini`, `Copilot`, `Cursor`, `OpenCode`, `Agents`, and `All`. User installs are available across projects. Workspace installs require `-RepoRoot` and affect only that repository. `RepoRoot` is the repository root—the folder you get by right-clicking the repository name in GitHub Desktop and choosing **Copy repo path**:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -RepoRoot '<path-to-the-repository>' `
  -SetupProject `
  -StartPath '<path-to-the-repository>'
```

The installer recursively copies the complete skill directory and records managed relative paths and SHA-256 hashes. Updates refuse customized managed files unless `-Force`; unknown files and local additions are preserved. Legacy v1 metadata is upgraded conservatively.

Individual provider targets use their branded directories. `All` is a deduplicated hybrid install: it creates one interoperable `Agents` copy for Codex, Gemini, Copilot, Cursor, and OpenCode, plus one Claude copy.

Provider destinations:

| Provider | User | Workspace |
| --- | --- | --- |
| Codex | `~/.agents/skills/` | `.agents/skills/` |
| Claude Code | `~/.claude/skills/` | `.claude/skills/` |
| Gemini CLI | `~/.gemini/skills/` | `.gemini/skills/` |
| GitHub Copilot | `~/.copilot/skills/` | `.github/skills/` |
| Cursor | `~/.cursor/skills/` | `.cursor/skills/` |
| OpenCode | `~/.config/opencode/skills/` | `.opencode/skills/` |
| Agents interoperability | `~/.agents/skills/` | `.agents/skills/` |

Compatibility: native Windows with PowerShell 7.6+ (Core edition) is supported for the combined installer and local Unity Editor workflow. Codex, Claude Code, Gemini CLI, Copilot, Cursor, and OpenCode can consume the portable skill; `Agents` is the interoperable directory target. WSL, cloud-only agents, and remote agents without access to the local Windows Editor support skill-only installation at most, not Unity setup or queries.

Provider manifests remain packaging adapters. Portable instructions and bundled resources live together in `plugins/<plugin-name>/skills/<skill-name>/` so every provider receives the same workflow.

## Verify, update, uninstall, and readiness

The Codex plugin supplies the agent instructions. When setup is requested, Unity receives the read-only Editor exporter under `Assets/Editor/AgentContext/`. Runtime requests, responses, readiness, locks, results, and the artifact manifest live under `Library/AgentContext/`. The old project-root `AgentContext/` is left untouched and is no longer read.

```powershell
& '<installed-skill>\scripts\install-project.ps1' -UnityProjectRoot '<path-to-the-Unity-project>'
```

`UnityProjectRoot` is the folder that directly contains `Assets`, `Packages`, and `ProjectSettings`. For an explicitly supported legacy project without `Packages`, pass `-AllowLegacyProjectRoot`. In Unity Hub, right-click the project and choose **Show in Explorer**, then copy the path of the folder Explorer highlights. Do not copy the breadcrumb path at the top; it commonly identifies only the folder containing the Unity project.

The installer uses Git's resolved local exclude file, including for worktrees and submodules. Workspace skill installs also exclude the installed skill path (such as `/.agents/skills/unity-scene-context/`) locally, while leaving other `.agents` content discoverable and untouched. It excludes the exporter, its Unity metadata, and `Library/AgentContext/` without changing the shared `.gitignore`. In a non-Git project it installs successfully and warns that no local excludes were added.

For a source checkout, the plugin-root path below remains a compatibility wrapper:

```powershell
& '.\plugins\unity-scene-context\scripts\install-project.ps1' -UnityProjectRoot '<path-to-the-Unity-project>'
```

These paths are excluded locally so each developer can customize the exporter or generated context without accidentally changing everyone else's workflow. If a customization would benefit the whole team, remove the exporter path from `.git/info/exclude`, commit the intended files, and open a pull request. Keep generated `Library/AgentContext/` request, response, and result files local.

Use `-Force` when intentionally replacing a locally customized exporter with the repository version.

After setup, keep Unity Editor open and click or focus its window at least once. The exporter writes a fresh schema-3 `Library/AgentContext/exporter-ready.json` after it loads. A closed Editor or the 90-second readiness timeout is a successful installation with an explicit “installed, activation pending” warning; focus Unity and retry later.

Update with the same install command, adding `-Force` only for intentional replacement. Uninstall skill copies with `scripts/uninstall-agent-skill.ps1 -Name unity-scene-context -Provider All -Scope Workspace -RepoRoot '<repo>'`. It removes only recorded unchanged files by default, never runtime data, and only removes installer-added Git exclusions. Add `-RemoveProjectSetup` to remove unchanged exporter files and `-RemoveGeneratedContext` to explicitly remove `Library/AgentContext`; unknown and customized files are preserved unless `-Force` is supplied.

## Customize locally

Each developer can edit their cloned plugin and rerun the installer. Keep personal changes on a local branch or fork if they should not affect the shared baseline.

The skill and exporter implement one request contract. When changing operation or field names, update both together:

- `plugins/unity-scene-context/skills/unity-scene-context/`
- `plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext/`

Reinstall the plugin and start a new Codex thread after changing skill instructions.

## Add future skills

Prefer one plugin per independently installable capability. Every plugin belongs under `plugins/<plugin-name>/`, includes `.codex-plugin/plugin.json`, and has an entry in `.agents/plugins/marketplace.json`.

Use Codex's `plugin-creator` and `skill-creator` skills to scaffold and validate additions. Do not commit generated runtime data, credentials, local marketplace caches, or project-specific outputs.

Unity Scene Context 4.2 uses per-operation CLI compatibility checks: beta.9, beta.11, beta.12, and beta.13 are tested, and newer releases are eligible for supported-operation probing. Compatible or probe-eligible installations are retained unless replacement is explicit. Optional Pipeline diagnostics support bounded readiness waits, focused command search, and read-only console inspection. The exporter remains the authority for live freshness; Pipeline is never installed automatically. See [CLI compatibility and recovery](plugins/unity-scene-context/skills/unity-scene-context/references/cli-compatibility.md).

Identified blocking dialogs stop readiness waiting and bridge retries, preserving the original failure and bounded dialog diagnostics. After resolving the dialog, make a fresh request through the exporter status barrier.

Repository development uses [unity-cli-release-review](.agents/skills/unity-cli-release-review/SKILL.md) for read-only release comparisons against a recorded baseline. The manual `python tests/unity-cli-benchmark.py --cli <absolute-executable>` compares separate launches with `unity shell --protocol ndjson` (five warm-ups and twenty measured sequences, including startup/shutdown). Add `--project <absolute-project> --editor` only for an existing connected Editor; it never opens an Editor or installs Pipeline. Run `pwsh -NoProfile -File tests/unity-cli-benchmark.tests.ps1` for isolated transport cleanup checks. Both development tools are excluded from installation and the benchmark is excluded from ordinary regression execution.

## Development and verification

PowerShell 7.6+ is required for installation and runtime helpers. Version 4.0 drops Windows PowerShell 5.1 support; reinstall the portable skill to obtain the updated helpers. Editor schema 3.0 is unchanged.

Local regression testing and CI use the exact PowerShell version in `tests/toolchain.json` (currently 7.6.6). Install the [official Windows x64 MSI](https://github.com/PowerShell/PowerShell/releases/download/v7.6.6/PowerShell-7.6.6-win-x64.msi), restart your terminal, and run:

```powershell
pwsh -NoProfile -File ./tests/run-regression.ps1
```

The runner checks the toolchain and runs every automated suite in a fresh process under the same executable. Tests require Git, Python 3, and the Windows .NET Framework C# compiler for disposable CLI fixtures; runtime helpers do not require that compiler. CI downloads the pinned PowerShell archive and verifies its published SHA-256 checksum. Version updates must change the toolchain pin and pass this runner locally and in CI.
