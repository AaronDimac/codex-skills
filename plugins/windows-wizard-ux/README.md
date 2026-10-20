# Windows Wizard UX

Design, implement, refactor, and review Windows 11 desktop setup and provisioning wizards in C# and WPF. The skill focuses on clear task flow, prerequisite detection, configuration, installation, accessibility, and recovery.

The skill has no runtime dependencies. Use an Agent Skills-compatible client; the portable terminal installer requires PowerShell 7.6+. For Codex marketplace installation, see the [shared installation guide](../../docs/installation.md#install-through-the-codex-marketplace).

Install a portable copy for Codex from this checkout's root:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name windows-wizard-ux -Provider Codex -Scope User
```

## First use

In a repository with a WPF setup flow, ask:

> Use $windows-wizard-ux to review this setup wizard's navigation, accessibility, and recovery behavior. Recommend the smallest effective changes and cite the relevant files.

Expect a focused review grounded in the actual XAML, code, and available tests. When asked to implement changes, the skill follows existing project patterns and validates the resulting flow where tools are available.

## Updates and limitations

The portable workflow lives in [SKILL.md](skills/windows-wizard-ux/SKILL.md), with focused guidance in its `references/` directory. Portable installations are copies and do not update automatically; follow the shared [update and customization guidance](../../docs/installation.md#update-and-preserve-customizations) and [removal instructions](../../docs/installation.md#remove-portable-skills). Replacing differing installed files requires explicit `-Force`.

This is agent guidance, not a WPF library or installer. Recommendations depend on the project's source and available runtime checks; source inspection alone cannot verify screen-reader behavior, DPI scaling, cancellation, rollback, or actual installation behavior.
