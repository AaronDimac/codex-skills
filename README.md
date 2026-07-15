# Agent Skills

An opt-in collection of portable Agent Skills maintained by AaronDimac. Each skill has one canonical `SKILL.md` and can be installed for Codex, Claude Code, Gemini CLI, GitHub Copilot CLI, or Cursor. Clone or fork this repository so every developer can customize their local workflow without changing a project repository or another developer's installation.

## Available plugins

### Unity Scene Context

Provides token-efficient, read-only Unity scene, object, prefab, asset, Inspector, UnityEvent, and reference retrieval for files under `Assets/`. It searches compact JSONL indexes and requests focused details instead of reading large Unity YAML files.

Unity Scene Context uses a Windows-only workflow because Unity Editor and its automation are best supported there. Its API baseline is Unity 2019.4 LTS, where `GlobalObjectId` and the required prefab APIs are available. This repository has only demonstrated the exporter on Unity 6; other versions should be treated as best-effort until verified. UnityEvent extraction is the most version-sensitive feature because it reads Unity's internal serialized property names. It degrades to warnings when those properties differ.

## Install the marketplace

Clone this repository, then register that local clone as a marketplace:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
codex.cmd plugin marketplace add <absolute-path-to-codex-skills>
codex.cmd plugin add unity-scene-context@codex-skills
```

Start a new Codex thread after installing or updating a plugin.

## Install a portable skill directly

Clone this repository, then run the portable installer from PowerShell:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider Claude `
  -Scope User
```

Supported providers are `Codex`, `Claude`, `Gemini`, `Copilot`, `Cursor`, and `All`. User installs are available across projects. Workspace installs require `-WorkspaceRoot` and affect only that workspace:

```powershell
.\scripts\install-agent-skill.ps1 `
  -Name unity-scene-context `
  -Provider All `
  -Scope Workspace `
  -WorkspaceRoot '<path-to-a-project>'
```

The installer copies the complete skill directory, including references and scripts, and records the source plugin version in `.agent-skill-installation.json`. It refuses to overwrite locally customized skill files unless `-Force` is supplied. `All` deduplicates shared destinations such as `.agents/skills`, which Codex, Gemini, and Copilot support.

Provider destinations:

| Provider | User | Workspace |
| --- | --- | --- |
| Codex | `~/.agents/skills/` | `.agents/skills/` |
| Claude Code | `~/.claude/skills/` | `.claude/skills/` |
| Gemini CLI | `~/.agents/skills/` | `.agents/skills/` |
| GitHub Copilot CLI | `~/.agents/skills/` | `.agents/skills/` |
| Cursor | `~/.cursor/skills/` | `.cursor/skills/` |

Provider manifests remain packaging adapters. Keep portable instructions and bundled resources in `plugins/<plugin-name>/skills/<skill-name>/` so every provider receives the same workflow.

## Install Unity Scene Context into a project

The Codex plugin supplies the agent instructions. Unity also needs the read-only Editor exporter:

```powershell
& '<path-to-codex-skills>\plugins\unity-scene-context\scripts\install-project.ps1' `
  -ProjectRoot '<path-to-the-Unity-project>'
```

The installer copies the exporter to `Assets/Editor/AgentContext/` and adds that folder plus generated `AgentContext/` output to the clone's local `.git/info/exclude`. Nothing is added to the Unity repository's shared `.gitignore`.

These paths are excluded locally so each developer can customize the exporter or generated context without accidentally changing everyone else's workflow. If a customization would benefit the whole team, remove the exporter path from `.git/info/exclude`, commit the intended files, and open a pull request. Keep generated `AgentContext/` request, response, and result files local.

Use `-Force` when intentionally replacing a locally customized exporter with the repository version.

After the first install, keep Unity Editor open and click or focus its window at least once while the agent is working. This lets Unity refresh and compile the new Editor scripts. The exporter writes `AgentContext/exporter-ready.json` after it loads; subsequent requests can normally run in the background. If the ready file is absent or stale, focus Unity again and wait for compilation before retrying.

## Customize locally

Each developer can edit their cloned plugin and rerun the installer. Keep personal changes on a local branch or fork if they should not affect the shared baseline.

The skill and exporter implement one request contract. When changing operation or field names, update both together:

- `plugins/unity-scene-context/skills/unity-scene-context/`
- `plugins/unity-scene-context/assets/unity/Editor/AgentContext/`

Reinstall the plugin and start a new Codex thread after changing skill instructions.

## Add future skills

Prefer one plugin per independently installable capability. Every plugin belongs under `plugins/<plugin-name>/`, includes `.codex-plugin/plugin.json`, and has an entry in `.agents/plugins/marketplace.json`.

Use Codex's `plugin-creator` and `skill-creator` skills to scaffold and validate additions. Do not commit generated runtime data, credentials, local marketplace caches, or project-specific outputs.
