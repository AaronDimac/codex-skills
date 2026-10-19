# Agent Skills

An opt-in collection of portable [Agent Skills](https://agentskills.io/specification) maintained by AaronDimac. Each capability is independently installable, with a Codex plugin adapter and a self-contained skill for other compatible clients.

The tested core tier is Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. Other Agent Skills-compatible clients are best-effort. Individual plugins may have additional platform requirements.

## Available plugins

| Plugin | What it does | Setup |
| --- | --- | --- |
| [Unity Scene Context](plugins/unity-scene-context/README.md) | Read-only live Inspector queries, saved Unity asset inspection, diffs, commit summaries, and conflict analysis. | [Installation and requirements](plugins/unity-scene-context/README.md#installation) |

## Install skills

Choose the route that suits your setup:

- **Download the wizard:** open [GitHub Releases](https://github.com/AaronDimac/codex-skills/releases), choose the newest stable `installer-vX.Y.Z` release, and download `AgentSkillsInstaller-win-x64.exe`. Double-click it on Windows 11 x64; it includes the .NET runtime and matching skill bundle. Releases are built, tested, and uploaded manually by the maintainer.
- **Build the wizard from source:** clone this repository and follow the [desktop installer build instructions](tools/installer/README.md#build-and-run-from-source).
- **Install from a terminal:** clone this repository and use the portable installer below, or register the clone as a Codex marketplace.

The wizard supports all clients listed above, installation reviews, updates, and optional Unity project setup. Client applications must be installed separately.

### Terminal installation

With Git and PowerShell 7.6+ installed on native Windows:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
cd codex-skills
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name unity-scene-context -Provider Codex -Scope User
```

Replace `Codex` with your client from the [provider reference](plugins/unity-scene-context/README.md#provider-destinations). For workspace installation or live Unity project setup, follow the [installation guide](plugins/unity-scene-context/README.md#installation).

### Install through the Codex marketplace

Clone this repository, then register the local clone as a marketplace (replace the quoted placeholder with your clone's absolute path):

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
codex.cmd plugin marketplace add '<absolute-path-to-codex-skills>'
codex.cmd plugin add unity-scene-context@codex-skills
```

Start a new Codex thread after installing or updating a plugin. Follow the plugin's guide for any additional project setup.

For other clients, use the [portable installation routes](plugins/unity-scene-context/README.md#installation). The Codex adapter and portable installation deliver the same skill workflow.

## Customize and contribute

Clone or fork this repository to customize your local workflow. See [CONTRIBUTING.md](CONTRIBUTING.md) for repository structure, adding plugins, customization, and verification.
