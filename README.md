# Agent Skills

An opt-in collection of portable [Agent Skills](https://agentskills.io/specification) maintained by AaronDimac. Each capability is independently installable, with a Codex plugin adapter and a self-contained skill for other compatible clients.

The tested core tier is Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. Other Agent Skills-compatible clients are best-effort. Individual plugins may have additional platform requirements.

## Available plugins

| Plugin | What it does | Setup |
| --- | --- | --- |
| [Unity Scene Context](plugins/unity-scene-context/README.md) | Read-only live Inspector queries, saved Unity asset inspection, diffs, commit summaries, and conflict analysis. | [Installation and requirements](plugins/unity-scene-context/README.md#installation) |

## Install through the Codex marketplace

For a guided Windows installation, see the [desktop installer](tools/installer/README.md). It supports all clients listed above, installation reviews, updates, and optional Unity project setup. Published installer downloads appear under [GitHub Releases](https://github.com/AaronDimac/codex-skills/releases).

Clone this repository, then register the local clone as a marketplace:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
codex.cmd plugin marketplace add <absolute-path-to-codex-skills>
codex.cmd plugin add unity-scene-context@codex-skills
```

Start a new Codex thread after installing or updating a plugin. Follow the plugin's guide for any additional project setup.

For other clients, use the [portable installation routes](plugins/unity-scene-context/README.md#installation). The Codex adapter and portable installation deliver the same skill workflow.

## Customize and contribute

Clone or fork this repository to customize your local workflow. See [CONTRIBUTING.md](CONTRIBUTING.md) for repository structure, adding plugins, customization, and verification.
