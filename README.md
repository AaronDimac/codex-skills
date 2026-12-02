# Agent Skills

An opt-in collection of portable [Agent Skills](https://agentskills.io/specification) maintained by AaronDimac. Each capability is independently installable, with a Codex plugin adapter and a self-contained skill for other compatible clients.

The portable installer provides destinations for Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor, and OpenCode. Other Agent Skills-compatible clients are best-effort. Terminal installers require PowerShell 7.6+ and support Windows x64, Linux x64, and macOS ARM64. The desktop wizard and automatic Unity CLI installation remain Windows-only; individual plugins define runtime support.

- **Install a capability:** use the [shared installation guide](docs/installation.md) for client destinations, verification, updates, and removal, then follow the plugin's own setup guide.
- **Maintain the repository:** start with [CONTRIBUTING.md](CONTRIBUTING.md) for architecture, development prerequisites, and checks.
- **Add a capability:** follow [Add a plugin or skill](docs/adding-plugins.md) for a complete packaging example and an isolated installation check.
- **Evaluate Unity Scene Context:** see the [live Editor benchmark results and replication guide](docs/benchmarks/README.md) for XR-Apiary and Bruce Power.

## Available plugins

| Plugin | What it does | Recommended scope | Setup |
| --- | --- | --- | --- |
| [Documentation](plugins/documentation/README.md) | Write, review, audit, and maintain software documentation grounded in repository evidence. | User (across projects) | [Installation and first use](plugins/documentation/README.md#installation) |
| [Unity Scene Context](plugins/unity-scene-context/README.md) | Read-only live Inspector queries, saved Unity asset inspection, diffs, commit summaries, and conflict analysis. | Workspace (one repository) | [Installation and requirements](plugins/unity-scene-context/README.md#installation) |
| [Windows Wizard UX](plugins/windows-wizard-ux/README.md) | Design, implement, and review Windows 11 setup and provisioning wizards in C# and WPF. | Workspace (one repository) | [Installation and first use](plugins/windows-wizard-ux/README.md#installation) |

## Install skills

Use the [installation route comparison](docs/installation.md#choose-an-installation-route) to choose the desktop wizard, portable copies, or Codex marketplace packaging. Each plugin's setup guide lists any additional project requirements.

### Terminal installation

From the root of a source checkout, open the installation menu:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1
```

Choose skills, clients, and scopes, then review the destinations before installing. See the [terminal walkthrough](docs/installation.md#install-a-portable-skill) and [scripted examples](docs/installation.md#install-with-command-line-flags).

### Install through the Codex marketplace

Follow [Codex marketplace installation](docs/installation.md#install-through-the-codex-marketplace) for registration and plugin installation commands.

## Customize and contribute

Clone or fork this repository to customize your local workflow. See [CONTRIBUTING.md](CONTRIBUTING.md) for repository structure, adding plugins, customization, and verification.
