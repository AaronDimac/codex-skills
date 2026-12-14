# Install, verify, and manage skills

Use this guide for any skill packaged in this repository, including skills you add to a local fork. Check the plugin's README for its own runtime requirements and project setup. The current catalog is in the [repository README](../README.md#available-plugins).

## Choose an installation route

| Route | Use it when | What it installs |
| --- | --- | --- |
| [Windows desktop wizard](../tools/installer/README.md#download-and-use) | You want to review clients, destinations, updates, and optional project setup together | Selected skills or Codex plugins from a bundled release or trusted checkout |
| [Portable terminal installer](#install-a-portable-skill) | You want a terminal menu or a scriptable user or workspace installation | Complete skill directories in the selected client destinations |
| [Codex marketplace](#install-through-the-codex-marketplace) | You use Codex and want plugin packaging | The selected plugin, which can contain several skills |

Install and sign in to the client application separately. Terminal installers require PowerShell **7.6+ Core** on Windows x64, Linux x64, or macOS ARM64; install PowerShell separately on macOS/Linux. Windows PowerShell 5.1 is unsupported. Unity Scene Context supports saved workflows on these platforms; macOS/Linux project setup and live queries are experimental. Automatic Unity CLI installation remains Windows-only; elsewhere supply an existing CLI through PATH or `-UnityCliPath`. The desktop wizard targets Windows 11 x64 and can offer a PowerShell installation. Terminal installation from source also needs Git to clone the repository. Individual skills may need other tools; installing instructions alone does not install those dependencies.

## Recommended install scope

`User` installs for the current account across its projects; it is not a machine-wide install. `Workspace` installs into one repository. These are recommendations, and users can choose either scope.

| Skill | Recommended scope |
| --- | --- |
| Documentation | User |
| Unity Scene Context | Workspace |
| Windows Wizard UX | Workspace |

The terminal menu lets you choose scope separately for each skill. Each flag-based invocation installs one skill. The wizard applies one scope to all selected skills, so install separately to follow mixed recommendations. Codex marketplace plugin installs are user-scoped. Use the portable skill route for a workspace install.

## Prepare a source checkout

For either terminal route, open PowerShell 7 (`pwsh`), clone once, and run subsequent commands from the clone's root. The desktop wizard can use a bundled release without a clone.

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
Set-Location codex-skills
```

For a workspace install, use the absolute path of the project where you want the skill. In a PowerShell window open at that project root, run `(Get-Location).Path` to get the path. Run the installer from the skills checkout. Passing `-RepoRoot .` there would install into the checkout itself.

## Install a portable skill

1. From the source checkout, run the installer without flags in an interactive terminal.

   ```powershell
   pwsh -NoProfile -File ./scripts/install-agent-skill.ps1
   ```

2. Type `/text` to search by title, skill ID, or plugin description. Type `/` to clear the filter. Enter one visible skill number or a comma-separated list to toggle those skills. The numbers stay the same as you filter, and the selection summary lists checked skills even when they are hidden. Press Enter to continue with your selection. For each skill, choose clients and **User** or **Workspace** scope. You can use a different workspace folder for each skill. Press Enter to accept a displayed default or type `q` to cancel.
3. If you selected Unity Scene Context, review the Unity CLI and project setup choices. You can install the skill by itself or include the live Editor exporter and eligible dependencies. See the [Unity setup guide](../plugins/unity-scene-context/README.md#terminal-menu) for the paths and dependency options.
4. Review the selected skill IDs, clients, scopes, destinations, and file changes. Approve any listed replacements that should proceed. Choose **Install** to apply the batch, **Edit selections** to return to your checked skills and choose their install settings again, or **Cancel** to exit. A blocked or declined change prevents the batch from starting. If an operation fails after the batch starts, the installer reports what completed and what is pending.
5. Start a new client session, then [verify the installation](#verify-installation-and-first-use).

### Install with command-line flags

List the available skill names, plugin versions, and descriptions without entering the menu or installing anything.

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -List
```

Use `-Name` and `-Provider` for scripts, CI, and terminals with redirected input. Add `-WhatIf` to preview the selected installation.

Choose a skill directory name from `plugins/<plugin>/skills/<name>/`, and a provider from the [destination table](#provider-destinations). Unity Scene Context is recommended for one workspace. Preview and then install it for Codex with the target repository path:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name unity-scene-context -Provider Codex -Scope Workspace -RepoRoot '<absolute-workspace-path>' -WhatIf
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name unity-scene-context -Provider Codex -Scope Workspace -RepoRoot '<absolute-workspace-path>'
```

For Documentation, use the recommended User scope:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name documentation -Provider Codex -Scope User -WhatIf
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name documentation -Provider Codex -Scope User
```

For a skill added to your checkout, substitute its skill name. The terminal installer requires a matching `SKILL.md` under exactly one plugin and that plugin's manifest. The wizard and release bundle additionally discover entries through the marketplace catalog; follow [Add a plugin or skill](adding-plugins.md) to make a new capability available through every route.

To install only for one existing workspace, replace `<absolute-workspace-path>` with the target repository's absolute path:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 `
  -Name unity-scene-context -Provider Claude -Scope Workspace `
  -RepoRoot '<absolute-workspace-path>' -WhatIf
```

Review the destination and rerun without `-WhatIf` to install. `RepoRoot` is the client's target workspace, not this skills checkout. Workspace installs add a local Git exclusion when a Git worktree is detected; they do not edit the target's shared `.gitignore`. Without Git, installation proceeds with a warning and no exclusion.

For Unity Scene Context, the flag-based installer can [combine portable installation and live Editor setup](../plugins/unity-scene-context/README.md#combined-portable-skill-and-project-installation). Live setup needs the actual Unity project root, which may be nested inside the workspace.

## Install through the Codex marketplace

On Windows, use `codex.cmd` if execution policy blocks the npm PowerShell shim.

With Codex CLI installed, register the [source checkout](#prepare-a-source-checkout) as a marketplace. Replace the quoted placeholder with the clone's absolute path:

```powershell
codex plugin marketplace add '<absolute-path-to-codex-skills>'
codex plugin add unity-scene-context@codex-skills
```

Marketplace commands select the plugin name, which can differ from its skill names. Start a new Codex thread after installing or updating a plugin, and follow its README for any additional project setup. The Codex adapter and portable installation deliver the same skill workflow.

## Provider destinations

These are the paths implemented by the repository installer. `~` means the current user's home/profile directory. Each installation adds a directory named after the skill.

| Client (`-Provider`) | `-Scope User` | `-Scope Workspace`, relative to `RepoRoot` |
| --- | --- | --- |
| [Codex](https://learn.chatgpt.com/docs/codex/cli) (`Codex`) | `~/.agents/skills/` | `.agents/skills/` |
| [Claude Code](https://code.claude.com/docs/en/overview) (`Claude`) | `~/.claude/skills/` | `.claude/skills/` |
| [Gemini CLI](https://github.com/google-gemini/gemini-cli) (`Gemini`) | `~/.gemini/skills/` | `.gemini/skills/` |
| [GitHub Copilot](https://docs.github.com/en/copilot) (`Copilot`) | `~/.copilot/skills/` | `.github/skills/` |
| [Cursor](https://cursor.com/) (`Cursor`) | `~/.cursor/skills/` | `.cursor/skills/` |
| [OpenCode](https://opencode.ai/) (`OpenCode`) | `~/.config/opencode/skills/` | `.opencode/skills/` |
| `Agents` | `~/.agents/skills/` | `.agents/skills/` |

In the terminal menu, select the clients you want. Codex and Agents share a destination, so selecting both installs one copy there. The desktop wizard also deduplicates shared destinations. In the flag-based installer, `-Provider All` installs two copies in the shared `Agents` and Claude locations. Use an individual provider when you need its specific location.

For an unlisted Agent Skills-compatible client, check that client's documented skill directory and runtime support. You can copy the complete skill directory there manually, preserving its relative paths. This is a best-effort route: repository update metadata, uninstall, and client discovery verification do not cover a manual copy.

## Verify installation and first use

Start a new client session after installation or an update, opening the intended workspace for workspace installs. For a Codex User installation of Documentation, check the files and recorded version:

```powershell
$installedSkill = Join-Path ([Environment]::GetFolderPath('UserProfile')) '.agents/skills/documentation'
Test-Path (Join-Path $installedSkill 'SKILL.md')
Get-Content -LiteralPath (Join-Path $installedSkill '.agent-skill-installation.json')
```

Expect `True` and installation metadata containing the plugin version and managed file hashes. This verifies the files, not client discovery or runtime activation. Confirm that your client lists the skill or loads it when explicitly requested. For Unity Scene Context, ask: “Use unity-scene-context to inspect the saved objects in `Assets/Main.unity` in my project,” substituting an existing scene path. Saved inspection should return bounded semantic context; live queries additionally require [exporter verification](../plugins/unity-scene-context/README.md#verify-and-use).

## Update and preserve customizations

Update your checkout to the source revision you intend to use, then reopen the menu or preview and rerun the original flag-based command. Portable installs are copies, so editing the checkout does not update them automatically. Compare any conflicting destination files with the new source and back up changes you want to keep.

The menu asks you to approve differing destination files, including ordinary version updates, separately for each affected destination. With flags, use `-Force` for an intentional replacement. Unknown local additions are preserved, while obsolete recorded files can be removed. The wizard has a separate [reviewed update and backup workflow](../tools/installer/README.md#updates-customization-and-recovery).

For marketplace installation, use the wizard's review flow or your installed Codex CLI's plugin commands. Keep the registered source checkout available, and start a new thread after updating. Avoid installing the same skill both as a portable copy and as a marketplace plugin; that can expose duplicates.

## Remove portable skills

Use the same name, provider, scope, and workspace used during installation. Preview first:

```powershell
pwsh -NoProfile -File ./scripts/uninstall-agent-skill.ps1 `
  -Name unity-scene-context -Provider Codex -Scope User -WhatIf
```

Rerun without `-WhatIf` to remove the recorded files. Customized managed files and unknown local additions are preserved by default. `-Force` allows removal of customized recorded files. Missing installation metadata means no managed files are removed. Uninstall removes recorded exclusions only when they also have the installer's marker in the local Git exclude file and no protected content remains. Exclusions for preserved content and unmarked exclusions, including those from older installations, are retained with a warning for manual review. Uninstall removes the metadata; keep a copy if you need to track preserved customizations afterward.

`All` removes only the shared and Claude copies. To remove a Codex marketplace plugin instead, use its plugin name and marketplace name:

```powershell
codex plugin remove unity-scene-context@codex-skills
```

The portable uninstaller does not remove marketplace registrations. Unity exporter and generated-context cleanup have separate switches and effects; read the [Unity removal guide](../plugins/unity-scene-context/README.md#update-customization-and-removal) before using them. Removing agent instructions does not remove project setup or optional dependencies.

## Troubleshoot setup

| Symptom | Check and next action |
| --- | --- |
| `pwsh` is missing or the version is rejected | Install PowerShell Core 7.6+; open a new terminal and run `pwsh -NoProfile -Command '$PSVersionTable.PSVersion'`. Maintainer regressions require the exact pinned version. |
| The menu needs an interactive terminal | Run the command in an open terminal or use [command-line flags](#install-with-command-line-flags) for redirected input and automation. |
| Unknown or ambiguous skill name | Use the skill directory name, not a display name. Ensure only one plugin contains it. |
| Workspace path is rejected | Enter an existing folder in the menu, or pass it with `-Scope Workspace -RepoRoot '<absolute-path>'`. |
| Files have local changes | Compare and back them up before approving replacement in the menu or passing `-Force`. For the desktop wizard, use its reviewed update and backup workflow. |
| Client cannot find the skill | Check the provider destination, open the correct workspace, start a new session, and check for duplicate marketplace/manual/portable copies. |
| Skill loads but a helper fails | Check the plugin's runtime prerequisites. File installation alone does not verify a running Editor, optional package, or external executable. |
| Unity activation is pending | Open and focus the intended Editor, then follow the [Unity troubleshooting guide](../plugins/unity-scene-context/skills/unity-scene-context/references/troubleshooting.md). |

For a reproducible issue, include the source revision or release, plugin version, installation route, provider, scope, PowerShell version, exact failing command, and error output. Redact private paths and project data as needed. Wizard logs are available through **Open data folder**.
