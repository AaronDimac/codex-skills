# Agent Skills Installer

A Windows desktop wizard for installing and updating this repository's skills, with optional Unity project setup. Built with C# / WPF and .NET 10. The wizard targets Windows 11 x64.

For provider destinations and the lifecycle of portable skills, see the [shared installation guide](../../docs/installation.md). Maintainers can start with [CONTRIBUTING.md](../../CONTRIBUTING.md); capability authors should follow [Add a plugin or skill](../../docs/adding-plugins.md). This page covers wizard-specific operation, building, and release acceptance.

## Download and use

From [GitHub Releases](https://github.com/AaronDimac/codex-skills/releases), choose the newest stable `installer-vX.Y.Z` release and download **AgentSkillsInstaller-win-x64.exe** from its **Assets**. Double-click it in File Explorer. Published executables include a matching skill bundle and the .NET runtime; no clone or .NET installation is needed. GitHub's automatic **Source code** archives are source snapshots, not the built wizard. Releases are built, tested, and uploaded manually by the maintainer.

If no installer release is published yet, or you prefer your own build, use the [source instructions](#build-and-run-from-source). To install without the wizard, use the [terminal installer](../../docs/installation.md#install-a-portable-skill).

1. On **Setup**, choose skills, clients, and the repository folder. **Find skills** searches by title, ID, or description. The selection count shows how many checked skills the search hides. Clear the search and use **Selected only** to see every checked skill. The included bundle is used automatically. **Change skill source** offers release downloads and trusted local checkouts.
2. The wizard discovers Unity projects inside the repository. A single result is selected automatically; multiple results require a choice. Repository and Unity project paths remain separate.
3. **Recommended Setup** installs the live exporter, CLI diagnostics, and Pipeline integration. **Advanced Setup** supports saved-assets-only inspection, exporter-only operation, and optional diagnostics. Turning a feature off leaves existing installations untouched. For projects older than Unity 6, choose **Use core setup** to omit Pipeline explicitly.
4. Review component actions and destinations, approve any specific replacements, then select **Install / update**. Healthy current components are kept. If all components are current, select **Finish** to verify without installation.
5. Read the results and start a new agent session. If Unity activation is pending, open and focus the intended Editor and select **Verify setup**. **Retry remaining setup** detects the current state and opens a fresh review.

Discovery checks `Assets`, `Packages`, `ProjectSettings`, `ProjectSettings/ProjectVersion.txt`, and a valid `Packages/manifest.json`. It searches descendants only, to depth six with a 10,000-directory budget, skipping generated directories (including `.utmp`) and links. Confirmed Unity projects are search boundaries: their contents are not scanned, while sibling folders remain eligible. Inaccessible branches and search limits prevent automatic selection; choose a project explicitly inside the repository. A Git checkout is not required.

The wizard recommends bundled targets, CLI `1.1.0` and Pipeline `1.0.1`, and updates older vendor/registry installations to those versions. Eligible untested CLI versions still undergo operation validation. Newer and custom Pipeline dependencies are preserved with an unverified compatibility result. Advanced Setup can request the reviewed package with replacement approval at review. The review discloses possible companion agent-skill updates, which this installer suppresses on CLI versions that expose `--no-skill`. Failed detection requires correction before setup. A CLI outside the standard user-global location must be updated externally or replaced by locating a supported executable.

Selecting a local source permits execution of its installation scripts. Review unfamiliar checkouts before using them. The wizard never pulls or rewrites a local checkout.

### Client prerequisites

Use the [shared client prerequisites and destination table](../../docs/installation.md#choose-an-installation-route) to choose your installation target. The wizard does not install or sign in to client applications.

PowerShell must resolve as `pwsh.exe` for the installed runtime helpers. If missing, the wizard offers the official pinned PowerShell ZIP installation for the current user and discloses the user PATH change. Restart existing AI clients afterward. If an older system PATH entry takes precedence, correct that entry and recheck. Check the selected plugin's README for runtime dependencies; the wizard does not install Git or Unity.

## Updates, customization, and recovery

**Latest GitHub release** checks stable installer releases; plugin versions remain independent. Skill updates use the same review flow as installation. **App updates** opens the release page to download a new executable; the app never replaces itself automatically.

Portable installation metadata records managed files and hashes. Unmodified managed files can update; customized or untracked conflicting files require explicit approval. Before replacing or deleting existing managed files, the wizard saves backups with original paths and hashes. Unknown files remain untouched. Existing marketplace registrations pointing elsewhere require a separate approval; portable and marketplace duplicates produce a warning.

Bundles live in stable, content-addressed user-local folders, independent of where the EXE was downloaded. Changing release bundles may require approving a marketplace registration change. Cached bundle contents are verified before reuse. Local source mode supports personal forks and edits.

Settings, remembered workspaces/projects, request files, logs, backups, and a process lock live under `%LOCALAPPDATA%/AgentSkillsInstaller`. Use **Open data folder** to inspect them. No telemetry is sent. Release checks and selected dependency downloads use the network. `AGENT_SKILLS_INSTALLER_DATA_ROOT` overrides this directory for isolated tests.

Stopping installation takes effect between operations. A running installer or package operation is allowed to finish. A failed operation can leave completed steps installed; results and backup logs identify completed work. Retry always generates a fresh plan. External dependency installation and Unity package resolution are not automatically rolled back. Unity setup requires exclusive access to the selected project; finish other agents' Editor operations first.

For removal and its known limitations, use the [shared removal guide](../../docs/installation.md#remove-portable-skills). Application signing is not configured in the repository; release notes should identify unsigned builds.

## Build and run from source

Install Git, the .NET 10 SDK, and the repository's [pinned PowerShell version](../../tests/toolchain.json). Clone the repository and launch the wizard:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
cd codex-skills
dotnet run --project tools/installer/AgentSkills.Installer
```

Select this checkout's root with **Select local checkout…** to install its current skills. Development builds without an embedded bundle start with the source picker.

For desktop installer changes, run these checks in addition to the [shared regressions](../../CONTRIBUTING.md#verification):

```powershell
dotnet build tools/installer/AgentSkills.Installer -c Release --nologo
dotnet run --project tools/installer/AgentSkills.Installer.Tests -c Release
```

To build a standalone EXE with an embedded skill bundle, also install Python 3 for plugin validation, then run from the repository root (replace `0.2.0` with your intended version):

```powershell
pwsh -NoProfile -File ./tools/installer/build-release.ps1 -Version 0.2.0
```

The script validates plugins, creates the skill bundle, and runs `dotnet publish` locally. It does not upload files or create a GitHub release. Double-click `tools/installer/artifacts/AgentSkillsInstaller-win-x64.exe` to launch the packaged wizard. Generated output stays gitignored under `tools/installer/artifacts/`; distribute it through release assets.

## Verify and publish a release manually

Use a clean checkout of the commit you intend to release. Install the [regression prerequisites](../../CONTRIBUTING.md#verification) and .NET 10 SDK, then run from the repository root:

```powershell
pwsh -NoProfile -File ./tests/run-regression.ps1
dotnet run --project tools/installer/AgentSkills.Installer.Tests -c Release
pwsh -NoProfile -File ./tools/installer/build-release.ps1 -Version 0.2.0
```

Stop if any command fails. Use a new `X.Y.Z` version for each release. The Windows regression workflow continues to run checks and build/test the installer; GitHub Actions does not package or publish releases.

The packaged executable also accepts `--smoke-test=<output-folder>` to check catalog search and selection, review, and a portable install into a disposable workspace. Set `AGENT_SKILLS_INSTALLER_DATA_ROOT` to an isolated directory when using this mode. It saves setup and review screenshots at default and minimum window sizes, a results screenshot, and `result.txt`. It removes its temporary workspace afterward.

Run the packaged smoke test before the manual checks:

```powershell
$smokeOutput = Join-Path ([IO.Path]::GetTempPath()) ('installer-smoke-' + [guid]::NewGuid().ToString('N'))
$previousDataRoot = $env:AGENT_SKILLS_INSTALLER_DATA_ROOT
try {
    $env:AGENT_SKILLS_INSTALLER_DATA_ROOT = Join-Path $smokeOutput 'data'
    $executable = Join-Path (Get-Location) 'tools/installer/artifacts/AgentSkillsInstaller-win-x64.exe'
    $process = Start-Process -FilePath $executable -ArgumentList "--smoke-test=$smokeOutput" -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(180000)) {
        Stop-Process -Id $process.Id -Force
        throw 'Packaged smoke test timed out.'
    }
    if ($process.ExitCode -ne 0) { throw 'Packaged smoke test failed.' }
    Get-Content -LiteralPath (Join-Path $smokeOutput 'result.txt')
}
finally { $env:AGENT_SKILLS_INSTALLER_DATA_ROOT = $previousDataRoot }
```

Inspect the images and results in `$smokeOutput`. After completing the [manual acceptance checks](#manual-release-acceptance):

1. Push the tested source commit to GitHub. Open the repository's **Releases** page and select **Draft a new release**.
2. Choose or create the tag `installer-vX.Y.Z`, matching the version passed to the build script. For a new tag, select the tested commit as its target. Creating a tag does not build or upload the installer.
3. Set a title such as `Agent Skills Installer X.Y.Z`. Describe the included skill changes, Windows 11 x64 requirement, how to download and run the EXE, and whether it is unsigned.
4. Attach all four files from the same `tools/installer/artifacts/` build: `AgentSkillsInstaller-win-x64.exe`, `skill-bundle.zip`, `catalog.json`, and `checksums.sha256`. Keep these names: the wizard's **Latest GitHub release** feature needs the bundle, catalog, and checksums as separate assets. Uploading only the EXE lets users run its embedded bundle but does not support that download feature.
5. Select **Save draft**, then review the version, target commit, notes, and attached files. If you sign the EXE, regenerate its entry in `checksums.sha256` before uploading. Never replace assets in an already published version.
6. For a stable release, leave **This is a pre-release** unchecked, select **Set as latest release** when offered, and click **Publish release**. Drafts and prereleases are excluded from the wizard's stable release lookup, which requires an `installer-v` tag.
7. Check the public release page and verify that the EXE and all companion assets are downloadable. Share that release page with users.

See GitHub's [manual release instructions](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository) for the release form.

### Manual release acceptance

- On a clean Windows 11 x64 machine without Git, .NET, or PowerShell, launch the EXE, install PowerShell with consent, and install a portable skill from the included bundle.
- Exercise client multi-selection, workspace paths containing spaces and Unicode, and user/workspace transitions.
- With Codex CLI available, install and update through an isolated Codex profile; verify plugin versions and source-registration conflict handling.
- With a disposable Unity project, verify closed-Editor activation pending, then open and focus Unity and retry verification. If testing optional Pipeline, inspect package changes and compilation results.
- Check keyboard navigation, folder pickers, readable results, and layout at 100%, 150%, and 200% display scaling.
- Test offline bundle reuse, a failed download, stopping between operations, customized-file backups, and retry after partial completion.

## Structured installer interface

`scripts/invoke-skill-installer.ps1 -Action inspect|discover|plan|apply|verify -RequestPath <json>` emits version-1 newline-delimited JSON. Records have `schemaVersion`, `type` (`progress`, `log`, or final `result`), and `data`. The final result reports failures even when earlier operations completed; exit code is nonzero for failure. This adapter invokes the existing installers in child processes. Their script arguments and readable output remain supported.

The desktop wizard sends `schemaVersion: 2`. `inspect` advertises `supportedRequestVersions`; incompatible sources produce an actionable error before setup. Version-1 requests and terminal flags retain their existing explicit-install/replacement semantics.

Version-2 requests retain `skills`, `providers`, `scope`, `repoRoot`, and `codexRoute`. Unity intent is expressed through `setupMode` (`recommended` or `advanced`), `setupProject`, `unityProjectRoot`, `manageUnityCli`, and `manageUnityPipeline`. Recommended mode enables all three Unity components. Advanced Pipeline requires CLI diagnostics and live project setup. `unityCliPath` resolves detection ambiguity; `repairUnityCli` requests repair only for an identified user-global CLI that reports a supported version but fails command checks, with explicit review approval; `useReviewedPipeline` explicitly requests the reviewed target for a newer/custom dependency. There are no normal manual version or replacement controls.

`discover` accepts `repoRoot` and an optional `cancelPath`, returning `candidates`, `complete`, and `issues`. `plan` returns component actions, health observations, file states, warnings, and a `planId`. `apply` requires that ID, optional `replaceFiles`, `replaceMarketplace`, and an `approveDependencies` list of operation kinds requiring replacement approval. Plans are revalidated under the installation lock, with component and package hashes rechecked before their operation. Keep operations verify without invoking installers. Version-2 apply results distinguish `completed`, `activationPending`, `partial`, `cancelled`, and `failed`. The `verify` action only checks current state and returns per-operation verification in a `verified` result.

Run `tests/unity-wizard-setup.ps1` for isolated discovery, policy, installation, no-op repetition and stale-plan checks. For live package qualification in a disposable project, run `tests/unity-wizard-live.ps1 -EditorPath <installed-Editor> -EditorVersion <version>`. The latter downloads the exact Pipeline target and launches its own hidden Editor, leaving existing projects untouched. It retains its temporary logs for diagnosis.

For the optional `installation.json` descriptor and supported project adapters, see [project setup authoring](../../docs/adding-plugins.md#decide-whether-project-setup-is-needed).
