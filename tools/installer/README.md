# Agent Skills Installer

A Windows desktop wizard for installing and updating this repository's skills, with optional Unity project setup. Built with C# / WPF and .NET 10. The wizard targets Windows 11 x64.

For provider destinations and the lifecycle of portable skills, see the [shared installation guide](../../docs/installation.md). Maintainers can start with [CONTRIBUTING.md](../../CONTRIBUTING.md); capability authors should follow [Add a plugin or skill](../../docs/adding-plugins.md). This page covers wizard-specific operation, building, and release acceptance.

## Download and use

From [GitHub Releases](https://github.com/AaronDimac/codex-skills/releases), choose the newest stable `installer-vX.Y.Z` release and download **AgentSkillsInstaller-win-x64.exe** from its **Assets**. [Verify the download](#verify-release-downloads), then open it in File Explorer. The executable includes a matching skill bundle and the .NET runtime.

If no installer release is published yet, or you prefer your own build, use the [source instructions](#build-and-run-from-source). To install without the wizard, use the [terminal installer](../../docs/installation.md#install-a-portable-skill).

1. On **Setup**, choose skills, clients, and the installation scope. Choose a repository folder for a workspace install or live Unity setup. **Find skills** searches by title, ID, or description. The selection count shows how many checked skills the search hides. Clear the search and use **Selected only** to see every checked skill. The included bundle is used automatically. **Skill source and prerequisites** offers release downloads and trusted local checkouts.
2. For live Unity setup, the wizard discovers Unity projects inside the repository. A single result is selected automatically. If there are multiple results, choose a project from the list. If there are no results, use **Choose project folder…**. Repository and Unity project paths remain separate.
3. **Recommended Setup** installs the live exporter, CLI diagnostics, and Pipeline integration. **Advanced Setup** supports saved-assets-only inspection, exporter-only operation, and optional diagnostics. Turning a feature off leaves existing installations untouched. For projects older than Unity 6, choose **Use core setup** to omit Pipeline explicitly.
4. Review the planned actions and resolve any blockers. Approve each listed replacement, then select **Install / update**. Healthy current components are kept. If all components are current, select **Verify setup**.
5. Results show the outcome and the reported component results. After success, select **Close** and start a new agent session. If Unity activation is pending, open and focus the intended Editor and select **Verify setup**. After an incomplete, failed, or stopped run, **Retry remaining setup** detects the current state and opens a fresh review.

Verification waits up to 15 seconds for the live exporter. For Pipeline, it checks the resolved package version and asks the CLI for readiness of the same Editor process. The verification result reports each component's readiness separately.

Use **Recent repositories** to reuse a previously recorded workspace. The most recently used repository appears first. **Scan again** refreshes the project list. The selected Unity folder and its full path appear together. Use **Copy path** to copy the full project, source or destination path. Review and Results show this action only for fully qualified paths.

Discovery checks `Assets`, `Packages`, `ProjectSettings`, `ProjectSettings/ProjectVersion.txt`, and a valid `Packages/manifest.json`. It checks shallower folders before deeper ones within a 10,000-directory budget. It skips generated folders, Python virtual environments, and directory links. The scan stops descending once it confirms a Unity project and still checks its siblings. If the scan is incomplete, choose a result from the list or use **Choose project folder…**. Keep **Repository folder** set to the workspace root so workspace-scoped skills stay there. A Git checkout is optional.

If the Codex marketplace check fails for a repository-scoped skill, select **Workspace** under **Client applications** and review again. Workspace scope uses **Portable skill copy** at the repository root. With Codex selected and **User** scope, you can choose **Portable skill copy** from **Codex installation route**.

Recommended Setup and Advanced Setup install or update selected dependencies to the latest stable versions supported by the installer. This build targets Unity CLI `1.3.0` and Unity Pipeline `1.1.0`. Review shows the installed and target versions. Replacing a newer version, including a higher-numbered beta or experimental build, or switching a Git or local Pipeline source to the stable registry package requires explicit approval. In Advanced Setup, clear **Pipeline integration** if you want to keep a custom package.

A CLI outside the standard user-global location must be changed through its original installation method, or you can locate an executable at the supported version under **Unity CLI recovery** in Advanced Setup. This section is available when **Unity CLI diagnostics and recovery** is selected. Resolve failed detection before installing. Review also discloses possible companion agent-skill updates. The installer suppresses those updates on CLI versions that expose `--no-skill`. See [how Unity Scene Context uses these dependencies](../../plugins/unity-scene-context/README.md#how-unity-scene-context-works).

Selecting a local source permits execution of its installation scripts. Review unfamiliar checkouts before using them. The wizard never pulls or rewrites a local checkout.

### Client prerequisites

Use the [shared client prerequisites and destination table](../../docs/installation.md#choose-an-installation-route) to choose your installation target. The wizard does not install or sign in to client applications.

PowerShell must resolve as `pwsh.exe` for the installed runtime helpers. If missing, the wizard offers the official pinned PowerShell ZIP installation for the current user and discloses the user PATH change. Restart existing AI clients afterward. If an older system PATH entry takes precedence, correct that entry and recheck. Check the selected plugin's README for runtime dependencies; the wizard does not install Git or Unity.

## Updates, customization, and recovery

**Latest GitHub release** checks stable installer releases; plugin versions remain independent. Skill updates use the same review flow as installation. **App updates** opens the release page to download a new executable; the app never replaces itself automatically.

Portable installation metadata records managed files and hashes. Unmodified managed files can update. If a customized or untracked file differs from the installer copy, Review lists it under **Files to replace**. Select **Back up and replace existing files** to continue or go back and choose another destination. The wizard records the original paths and hashes in its backups. Unknown files remain untouched. Existing marketplace registrations pointing elsewhere require separate approval.

Bundles live in stable, content-addressed user-local folders, independent of where the EXE was downloaded. Changing release bundles may require approving a marketplace registration change. Cached bundle contents are verified before reuse. Local source mode supports personal forks and edits.

Settings, remembered workspaces/projects, request files, logs, backups, and a process lock live under `%LOCALAPPDATA%/AgentSkillsInstaller`. Use **Open data folder** to inspect them. No telemetry is sent. Release checks and selected dependency downloads use the network. `AGENT_SKILLS_INSTALLER_DATA_ROOT` overrides this directory for isolated tests.

Stopping installation takes effect between operations. A running installer or package operation is allowed to finish. A failed operation can leave completed steps installed; results and backup logs identify completed work. Retry always generates a fresh plan. External dependency installation and Unity package resolution are not automatically rolled back. Unity setup requires exclusive access to the selected project; finish other agents' Editor operations first.

For removal and its known limitations, use the [shared removal guide](../../docs/installation.md#remove-portable-skills).

## Verify release downloads

**The Windows installer is unsigned.** We don’t expect to add Windows code signing in the near future.

Before running the EXE, use the GitHub CLI to verify that the **Draft installer release** workflow on `main` produced your download. Run this command from the download folder.

```powershell
gh attestation verify ./AgentSkillsInstaller-win-x64.exe --repo AaronDimac/codex-skills --signer-workflow AaronDimac/codex-skills/.github/workflows/installer-release.yml --source-ref refs/heads/main --deny-self-hosted-runners
```

The workflow also attests `skill-bundle.zip`, `catalog.json`, and `checksums.sha256`. Substitute each filename to verify it. Older releases may lack attestations. If verification fails, stop before running or installing that download.

For downloaded skill updates, the wizard checks the published SHA-256 digests, matches the catalog version to the release tag, and verifies the catalog and bundle attestations against the release workflow and tagged commit before loading them. This requires GitHub CLI (`gh`) in an absolute PATH directory other than the current directory, network access, and authentication when GitHub requires it. If verification cannot run or fails, the wizard leaves the download unloaded. The embedded bundle and trusted local checkout remain available.

## Build and run from source

Install Git, the .NET 10 SDK, and the repository's [pinned PowerShell version](../../tests/toolchain.json). Clone the repository and launch the wizard:

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
cd codex-skills
dotnet run --project tools/installer/AgentSkills.Installer
```

Select this checkout's root with **Select checkout…** to install its current skills. Development builds without an embedded bundle open **Skill source and prerequisites** automatically.

For visual editing in Visual Studio, see the [Wizard design guide](https://github.com/AaronDimac/codex-skills/blob/main/tools/installer/design.md).

For desktop installer changes, run these checks in addition to the [shared regressions](../../CONTRIBUTING.md#verification):

```powershell
dotnet build tools/installer/AgentSkills.Installer -c Release --nologo
dotnet run --project tools/installer/AgentSkills.Installer.Tests -c Release
```

To build a standalone EXE with an embedded skill bundle, also install Python 3 for plugin validation, then run from the repository root (replace `0.2.0` with your intended version):

```powershell
pwsh -NoProfile -File ./tools/installer/build-release.ps1 -Version 0.2.0
```

The script validates plugins, packages Git-tracked release inputs, and runs `dotnet publish` locally. Use a Git checkout. The build rejects tracked release inputs that match the repository's ignore rules. Open `tools/installer/artifacts/AgentSkillsInstaller-win-x64.exe` to launch the packaged wizard. Build output goes under `tools/installer/artifacts/`.

## Verify a packaged build

Extract `tools/installer/artifacts/skill-bundle.zip` into a new folder outside the checkout. Open the bundled README in a Markdown viewer and verify the chart, installation instructions, and benchmark reports offline. Check that local links resolve within the extracted folder and that `AGENTS.md`, `.agents/skills/`, and `docs/maintainers/` are absent. Links to development sources on GitHub require network access.

The packaged executable also accepts `--smoke-test=<output-folder>` to check catalog search and selection, review, and a portable install into a disposable workspace. Set `AGENT_SKILLS_INSTALLER_DATA_ROOT` to an isolated directory when using this mode. It checks page scrolling, dropdown dismissal and column reflow. It saves screenshots of setup, project selection, review and results at several sizes, plus `result.txt`. It removes its temporary workspace afterward.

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

Inspect the images and results in `$smokeOutput`, then run the manual checks.

### Manual installer checks

- On a clean Windows 11 x64 machine without Git, .NET, or PowerShell, launch the EXE, install PowerShell with consent, and install a portable skill from the included bundle.
- Exercise client multi-selection, workspace paths containing spaces and Unicode, and user/workspace transitions.
- With Codex CLI available, install and update through an isolated Codex profile; verify plugin versions and source-registration conflict handling.
- With a disposable Unity project, verify closed-Editor activation pending, then open and focus Unity and retry verification. If testing optional Pipeline, inspect package changes and compilation results.
- Check keyboard navigation, folder pickers, readable results, and layout at 100%, 150%, and 200% display scaling.
- Test offline bundle reuse, a failed download, stopping between operations, customized-file backups, and retry after partial completion.

## Structured installer interface

`scripts/invoke-skill-installer.ps1 -Action inspect|discover|plan|apply|verify -RequestPath <json>` emits version-1 newline-delimited JSON. Records have `schemaVersion`, `type` (`progress`, `log`, or final `result`), and `data`. The final result reports failures even when earlier operations completed; exit code is nonzero for failure. This adapter invokes the existing installers in child processes. Their script arguments and readable output remain supported.

The desktop wizard sends `schemaVersion: 2`. `inspect` advertises `supportedRequestVersions`; incompatible sources produce an actionable error before setup. Version-1 requests and terminal flags retain their existing explicit-install/replacement semantics.

Version-2 requests retain `skills`, `providers`, `scope`, `repoRoot`, and `codexRoute`. Unity intent is expressed through `setupMode` (`recommended` or `advanced`), `setupProject`, `unityProjectRoot`, `manageUnityCli`, and `manageUnityPipeline`. Recommended mode enables all three Unity components. Advanced Pipeline requires CLI diagnostics and live project setup. Selected dependencies target the bundled stable versions. `unityCliPath` resolves detection ambiguity. `repairUnityCli` requests repair of an identified user-global CLI at the target version that fails command checks. Repair, switches from newer versions, and custom-source replacements require review approval.

`discover` accepts `repoRoot` and an optional `cancelPath`, returning `candidates`, `complete`, and `issues`. `plan` returns component actions, health observations, file states, warnings, and a `planId`. `apply` requires that ID, optional `replaceFiles`, `replaceMarketplace`, and an `approveDependencies` list of operation kinds requiring replacement approval. Plans are revalidated under the installation lock, with component and package hashes rechecked before their operation. Keep operations verify without invoking installers. Version-2 apply results distinguish `completed`, `activationPending`, `partial`, `cancelled`, and `failed`. The `verify` action only checks current state and returns per-operation verification in a `verified` result.

Run `tests/unity-wizard-setup.ps1` for isolated discovery, policy, installation, no-op repetition and stale-plan checks. For live package qualification in a disposable project, run `tests/unity-wizard-live.ps1 -EditorPath <installed-Editor> -EditorVersion <version>`. The latter downloads the exact Pipeline target and launches its own hidden Editor, leaving existing projects untouched. It retains its temporary logs for diagnosis.

For the optional `installation.json` descriptor and supported project adapters, see [project setup authoring](../../docs/adding-plugins.md#decide-whether-project-setup-is-needed).
