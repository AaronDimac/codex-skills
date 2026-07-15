# Codex Skills

An opt-in collection of Codex plugins maintained by DC MRC Studio. Clone or fork this repository so every developer can customize their local workflow without changing a project repository or another developer's installation.

## Available plugins

### Unity Scene Context

Provides token-efficient, read-only Unity scene, object, prefab, asset, Inspector, UnityEvent, and reference retrieval. It searches compact JSONL indexes and requests focused details instead of reading large Unity YAML files.

## Install the marketplace

Clone this repository, then register that local clone as a marketplace:

```powershell
git clone https://github.com/DC-MRC-Studio/codex-skills.git
codex.cmd plugin marketplace add <absolute-path-to-codex-skills>
codex.cmd plugin add unity-scene-context@codex-skills
```

Start a new Codex thread after installing or updating a plugin.

## Install Unity Scene Context into a project

The Codex plugin supplies the agent instructions. Unity also needs the read-only Editor exporter:

```powershell
& '<path-to-codex-skills>\plugins\unity-scene-context\scripts\install-project.ps1' `
  -ProjectRoot '<path-to-the-Unity-project>'
```

The installer copies the exporter to `Assets/Editor/AgentContext/` and adds that folder plus generated `AgentContext/` output to the clone's local `.git/info/exclude`. Nothing is added to the Unity repository's shared `.gitignore`.

Use `-Force` when intentionally replacing a locally customized exporter with the repository version.

## Customize locally

Each developer can edit their cloned plugin and rerun the installer. Keep personal changes on a local branch or fork if they should not affect the shared baseline.

The skill and exporter implement one request contract. When changing operation or field names, update both together:

- `plugins/unity-scene-context/skills/unity-scene-context/`
- `plugins/unity-scene-context/assets/unity/Editor/AgentContext/`

Reinstall the plugin and start a new Codex thread after changing skill instructions.

## Add future skills

Prefer one plugin per independently installable capability. Every plugin belongs under `plugins/<plugin-name>/`, includes `.codex-plugin/plugin.json`, and has an entry in `.agents/plugins/marketplace.json`.

Use Codex's `plugin-creator` and `skill-creator` skills to scaffold and validate additions. Do not commit generated runtime data, credentials, local marketplace caches, or project-specific outputs.
