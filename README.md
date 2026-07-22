# Agent Skills

An opt-in collection of portable [Agent Skills](https://agentskills.io/specification) maintained by AaronDimac. Each skill is self-contained and can also be distributed through a provider-specific adapter. Clone or fork this repository so every developer can customize their local workflow without changing a project repository or another developer's installation.

The tested core tier is Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. Other Agent Skills-compatible clients are best-effort. Skill discovery is portable across providers; the Unity runtime workflow itself remains Windows-only.

## Available plugins

### Unity Scene Context

Provides token-efficient, read-only Unity scene, object, prefab, asset, Inspector, UnityEvent, and reference retrieval for files under `Assets/`. It searches compact JSONL indexes, batches object details, and provides compact scene-wiring summaries instead of reading large Unity YAML files.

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

## Install the portable skill

Clone this repository, then run the portable installer from PowerShell:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider Claude `
  -Scope User
```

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
  -RepoRoot '<path-to-the-repository>'
```

The installer recursively copies the complete skill directory, including `SKILL.md`, references, scripts, and assets, and records the source plugin version in `.agent-skill-installation.json`. It compares hashes and refuses to overwrite locally customized skill files unless `-Force` is supplied.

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

Provider manifests remain packaging adapters. Portable instructions and bundled resources live together in `plugins/<plugin-name>/skills/<skill-name>/` so every provider receives the same workflow.

## Install Unity Scene Context into a project

The Codex plugin supplies the agent instructions. Unity also needs the read-only Editor exporter:

```powershell
& '<installed-skill>\scripts\install-project.ps1' `
  -UnityProjectRoot '<path-to-the-Unity-project>'
```

`UnityProjectRoot` is the folder that directly contains both `Assets` and `ProjectSettings`. In Unity Hub, right-click the project and choose **Show in Explorer**, then copy the path of the folder Explorer highlights. Do not copy the breadcrumb path at the top; it commonly identifies only the folder containing the Unity project.

The installer copies the exporter to `Assets/Editor/AgentContext/` and uses Git's resolved local exclude file, including for worktrees and submodules. It excludes the exporter directory, its Unity `.meta` file, and generated `AgentContext/` output without changing the shared `.gitignore`. It excludes `Assets/Editor.meta` only when it created the previously absent `Assets/Editor` directory. In a non-Git project it installs successfully and warns that no local excludes were added.

For a source checkout, the plugin-root path below remains a compatibility wrapper:

```powershell
& '.\plugins\unity-scene-context\scripts\install-project.ps1' -UnityProjectRoot '<path-to-the-Unity-project>'
```

These paths are excluded locally so each developer can customize the exporter or generated context without accidentally changing everyone else's workflow. If a customization would benefit the whole team, remove the exporter path from `.git/info/exclude`, commit the intended files, and open a pull request. Keep generated `AgentContext/` request, response, and result files local.

Use `-Force` when intentionally replacing a locally customized exporter with the repository version.

After the first install, keep Unity Editor open and click or focus its window at least once while the agent is working. This lets Unity refresh and compile the new Editor scripts. The exporter writes `AgentContext/exporter-ready.json` after it loads; subsequent requests can normally run in the background. If the ready file is absent or stale, focus Unity again and wait for compilation before retrying.

## Customize locally

Each developer can edit their cloned plugin and rerun the installer. Keep personal changes on a local branch or fork if they should not affect the shared baseline.

The skill and exporter implement one request contract. When changing operation or field names, update both together:

- `plugins/unity-scene-context/skills/unity-scene-context/`
- `plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext/`

Reinstall the plugin and start a new Codex thread after changing skill instructions.

## Add future skills

Prefer one plugin per independently installable capability. Every plugin belongs under `plugins/<plugin-name>/`, includes `.codex-plugin/plugin.json`, and has an entry in `.agents/plugins/marketplace.json`.

Use Codex's `plugin-creator` and `skill-creator` skills to scaffold and validate additions. Do not commit generated runtime data, credentials, local marketplace caches, or project-specific outputs.
