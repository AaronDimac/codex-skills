# Windows Wizard UX

Design, implement, refactor, and review Windows 11 desktop setup and provisioning wizards in C# and WPF. The skill focuses on clear task flow, prerequisite detection, configuration, installation, accessibility, and recovery.

## Installation

The skill has no runtime dependencies. Use an Agent Skills-compatible client. The portable terminal installer requires PowerShell 7.6+. The recommended scope is **Workspace**, so the skill is available in the repository containing the wizard. See the [shared installation guide](../../docs/installation.md#install-through-the-codex-marketplace) for user-scoped Codex marketplace installation.

Open the [terminal menu](../../docs/installation.md#install-a-portable-skill), select **windows-wizard-ux**, choose your client, and accept **Workspace** scope. Enter the repository where you'll use the skill. For a scripted Codex installation, run this command from the checkout root:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name windows-wizard-ux -Provider Codex -Scope Workspace -RepoRoot '<absolute-workspace-path>'
```

## First use

In a repository with a WPF setup flow, ask:

> Use $windows-wizard-ux to review this setup wizard's navigation, accessibility, and recovery behavior. Recommend the smallest effective changes and cite the relevant files.

Expect a focused review grounded in the actual XAML, code, and available tests. When asked to implement changes, the skill follows existing project patterns and validates the resulting flow where tools are available.

## Updates and limitations

In a [two-task pilot](../../docs/benchmarks/windows-wizard-prompt-pilot.md), both prompt variants caught the seeded recovery and approval problems. The reviewers saw fixture text only. Test the actual wizard with a failed install and a retry before relying on recovery behavior.

The portable workflow lives in [SKILL.md](skills/windows-wizard-ux/SKILL.md), with focused guidance in its `references/` directory. Follow the shared [update and customization guidance](../../docs/installation.md#update-and-preserve-customizations) and [removal instructions](../../docs/installation.md#remove-portable-skills).

This is agent guidance, not a WPF library or installer. Recommendations depend on the project's source and available runtime checks; source inspection alone cannot verify screen-reader behavior, DPI scaling, cancellation, rollback, or actual installation behavior.
