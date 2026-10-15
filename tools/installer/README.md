# Agent Skills Installer

A Windows desktop wizard for installing and updating this repository's skills, with optional Unity project setup. Built with C# / WPF and .NET 10. Windows 11 x64 is the supported first-release target.

## Download and use

From [GitHub Releases](https://github.com/AaronDimac/codex-skills/releases), choose an `installer-vX.Y.Z` release and download **AgentSkillsInstaller-win-x64.exe**. Run it directly. Published executables include a matching skill bundle and the .NET runtime; no clone or .NET installation is needed. If no installer release is published yet, build from this checkout using the instructions below.

1. Select capabilities from the included bundle, download the latest stable release, or choose a trusted local checkout.
2. Select clients and user or workspace installation. Codex recommends marketplace installation for user scope; portable copies are available for every supported client.
3. For Unity Scene Context, choose whether to install the live project exporter. Unity CLI and Pipeline remain optional.
4. Review destinations, versions, file changes, dependency installation, and any explicit replacement approvals.
5. Install, review each result, and start a new agent session. If Unity activation is pending, open and focus the intended Editor and select **Verify setup**.

Selecting a local source permits execution of its installation scripts. Review unfamiliar checkouts before using them. The wizard never pulls or rewrites a local checkout.

### Client prerequisites

Install and sign in to your chosen client separately. The wizard installs capabilities, not these applications:

- [Codex](https://developers.openai.com/codex/)
- [Claude Code](https://code.claude.com/docs/)
- [Gemini CLI](https://github.com/google-gemini/gemini-cli)
- [GitHub Copilot](https://docs.github.com/en/copilot)
- [Cursor](https://cursor.com/)
- [OpenCode](https://opencode.ai/)
- **Agents** installs to the generic Agent Skills directory for compatible clients.

PowerShell 7.6+ must resolve as `pwsh.exe` for the installed runtime helpers. If missing, the wizard offers the official pinned PowerShell ZIP installation for the current user and discloses the user PATH change. Restart existing AI clients afterward. If an older system PATH entry takes precedence, correct that entry and recheck. Git is optional for working-tree asset inspection; it is needed for staged/historical workflows and local Git excludes. The wizard does not install Git or Unity.

## Updates, customization, and recovery

**Latest GitHub release** checks stable installer releases; plugin versions remain independent. Skill updates use the same review flow as installation. **App updates** opens the release page to download a new executable; the app never replaces itself automatically.

Portable installation metadata records managed files and hashes. Unmodified managed files can update; customized or untracked conflicting files require explicit approval. Before replacing or deleting existing managed files, the wizard saves backups with original paths and hashes. Unknown files remain untouched. Existing marketplace registrations pointing elsewhere require a separate approval; portable and marketplace duplicates produce a warning.

Bundles live in stable, content-addressed user-local folders, independent of where the EXE was downloaded. Changing release bundles may require approving a marketplace registration change. Cached bundle contents are verified before reuse. Local source mode supports personal forks and edits.

Settings, remembered workspaces/projects, request files, logs, backups, and a process lock live under `%LOCALAPPDATA%/AgentSkillsInstaller`. Use **Open data folder** to inspect them. No telemetry is sent. Release checks and selected dependency downloads use the network. `AGENT_SKILLS_INSTALLER_DATA_ROOT` overrides this directory for isolated tests.

Stopping installation takes effect between operations. A running installer or package operation is allowed to finish. A failed operation can leave completed steps installed; results and backup logs identify completed work. Retry always generates a fresh plan. External dependency installation and Unity package resolution are not automatically rolled back. Unity setup requires exclusive access to the selected project; finish other agents' Editor operations first.

Removal remains available through the existing repository scripts. Application signing is not configured in the repository; draft release notes identify unsigned builds.

## Develop and verify

Install the .NET 10 SDK and the repository's pinned PowerShell version. From the repository root:

```powershell
dotnet run --project tools/installer/AgentSkills.Installer
dotnet run --project tools/installer/AgentSkills.Installer.Tests
pwsh -NoProfile -File tests/run-regression.ps1
pwsh -NoProfile -File tools/installer/build-release.ps1 -Version 0.1.0
```

Development builds without an embedded bundle start with the source picker. The release build creates the skill bundle before publishing, so the EXE includes it as an embedded resource. Generated output is ignored under `tools/installer/artifacts/`.

The packaging script produces the EXE, `skill-bundle.zip`, `catalog.json`, and `checksums.sha256`. Push an `installer-vX.Y.Z` tag, or dispatch **Installer release draft**, to run regression checks, build assets, and create a draft GitHub release. Inspect assets and complete manual checks before publishing. If signing an executable, regenerate its checksum before publication. Never replace the contents of an already published version.

The packaged executable also accepts `--smoke-test=<output-folder>` for offscreen rendering and a portable install into a separate disposable temporary workspace. Set `AGENT_SKILLS_INSTALLER_DATA_ROOT` to an isolated directory when using this mode. It produces five PNGs and `result.txt` and removes its temporary workspace afterward; normal usage does not run smoke tests.

### Manual release acceptance

- On a clean Windows 11 x64 machine without Git, .NET, or PowerShell, launch the EXE, install PowerShell with consent, and install a portable skill from the included bundle.
- Exercise client multi-selection, workspace paths containing spaces and Unicode, and user/workspace transitions.
- With Codex CLI available, install and update through an isolated Codex profile; verify plugin versions and source-registration conflict handling.
- With a disposable Unity project, verify closed-Editor activation pending, then open and focus Unity and retry verification. If testing optional Pipeline, inspect package changes and compilation results.
- Check keyboard navigation, folder pickers, readable results, and layout at 100%, 150%, and 200% display scaling.
- Test offline bundle reuse, a failed download, stopping between operations, customized-file backups, and retry after partial completion.

## Structured installer interface

`scripts/invoke-skill-installer.ps1 -Action inspect|plan|apply|verify -RequestPath <json>` emits version-1 newline-delimited JSON. Records have `schemaVersion`, `type` (`progress`, `log`, or final `result`), and `data`. The final result reports failures even when earlier operations completed; exit code is nonzero for failure. This adapter invokes the existing installers in child processes. Their script arguments and readable output remain supported.

Requests include `schemaVersion: 1`, arrays `skills` and `providers`, `scope` (`User` or `Workspace`), optional `repoRoot`, and `codexRoute` (`marketplace` or `portable`). Unity options are `setupProject`, `unityProjectRoot`, `installUnityCli`, `replaceUnityCli`, `unityCliPath`, `installUnityPipeline`, `replaceUnityPipeline`, and `unityPipelineVersion`.

`plan` returns operations, file states (`new`, `same`, `update`, `obsolete`, `conflict`, `blocked`), warnings, and a `planId`. `apply` requires that `planId`, an optional explicit `replaceFiles` path list, a separate `replaceMarketplace` boolean, and an optional `cancelPath` marker location. Plans are revalidated before apply and file hashes rechecked before each operation. `verify` checks installed managed files, Codex registration results, and the Unity exporter status without reinstalling.

Published plugins can provide `installation.json` schema 1 describing supported platforms, minimum PowerShell version, and an optional skill-owned Unity setup script, exporter source, and dependency contract. Catalog generation uses marketplace entries and plugin manifests, not a hardcoded skill list. Adding a new setup kind requires implementing and validating its adapter; arbitrary descriptors do not silently execute unknown setup kinds.
