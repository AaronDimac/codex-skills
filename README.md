# Agent Skills

Trace a Unity button to its callback, check whether a README still matches the code, or review how a Windows installer recovers from a failed update. Install the skills you need and ask your coding agent to work through the task in your project.

[Download the Windows installer](https://github.com/AaronDimac/codex-skills/releases) · [Install from a terminal](#terminal) · [Use the Codex marketplace](docs/installation.md#install-through-the-codex-marketplace)

## Available plugins

| Skill | Try asking your agent | Recommended scope |
| --- | --- | --- |
| [Unity Scene Context](plugins/unity-scene-context/README.md) | “Which methods does the Start button call, in order? Show the saved listener targets.” | One workspace |
| [Documentation](plugins/documentation/README.md) | “Check the quickstart against the install scripts. Fix any steps a new user couldn't follow.” | All your projects |
| [Windows Wizard UX](plugins/windows-wizard-ux/README.md) | “Review this WPF wizard. If the second step fails, what happens on Retry?” | One workspace |

## Get started

### Windows 11 x64

1. Download **AgentSkillsInstaller-win-x64.exe** from the newest stable [installer release](https://github.com/AaronDimac/codex-skills/releases) and [verify the download](tools/installer/README.md#verify-release-downloads).
2. Open the wizard. Choose your skills, clients and scope. For a workspace install, select the repository where you'll use the skills.
3. Select **Review changes**, check the destinations and any replacements, then select **Install / update**. Start a new client session and try a prompt above.

The wizard includes the skills. For live Unity inspection, follow the [Unity setup guide](plugins/unity-scene-context/README.md#installation) to connect the Editor.

### Terminal

Use Git and PowerShell 7.6+ on Windows x64, Linux x64 or macOS ARM64. The menu supports Codex, Claude Code, Gemini CLI, GitHub Copilot, Cursor and OpenCode.

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
Set-Location codex-skills
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1
```

For a first run, choose **Documentation**, your client and **User** scope. Review the destination and install. Open a new session in a project with a README and try the documentation prompt above. Look for specific commands and supporting file paths in the response.

[Script an install](docs/installation.md#install-with-command-line-flags) · [Verify setup](docs/installation.md#verify-installation-and-first-use) · [Update](docs/installation.md#update-and-preserve-customizations) · [Remove](docs/installation.md#remove-portable-skills)

## How much context does Unity inspection take?

A single callback can be buried in a large scene file. Unity Scene Context can ask a running Editor for the listener and target directly. On new questions about callbacks and prefab sources, compact queries used **43.5% less input on Project A** and **56.6% less on Project B** than an agent reading raw Unity YAML.

![Raw YAML vs live query input tokens. Project A 1,407,437 vs 795,474. Project B 1,553,378 vs 674,018. Project B with a fresh Editor 455,964 vs 296,366, a 35.0% reduction.](docs/benchmarks/live-input.svg)

Each pair compares two three-turn conversations. We counted pairs where both agents passed every required check. Totals include cached input. The fresh Editor rerun used the same Project B questions. These measurements do not establish a reduction in cost or elapsed time.

Results depend on the task. The [initial live implementation](docs/benchmarks/README.md#results) used **103.7% more** input. In a [separate saved-file study](tools/scene-bench/project-results.md), the skill used fewer gross tokens than direct search in **9 of 18** attempts. For one known ID, a text search can be enough.

Explore the [benchmark reports and data](docs/benchmarks/README.md), including the [Documentation comparison](docs/benchmarks/documentation-real-repository-comparison.md) and [Windows wizard pilot](docs/benchmarks/windows-wizard-prompt-pilot.md).

## More help

[Installation troubleshooting](docs/installation.md#troubleshoot-setup) · [Report a security issue](SECURITY.md) · [Contribute](CONTRIBUTING.md) · [License](LICENSE)
