# Code signing policy

> **Draft.** SignPath Foundation approval is pending. The release requirements below take effect after approval and after the signing workflow is in place.

<!-- Before publishing the policy, confirm the maintainer roles and MFA, remove the draft notice, and link this page as "Code signing policy" from the repository homepage, installer download instructions, and signed release notes. -->

Free code signing provided by [SignPath.io](https://about.signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

## Scope and responsibilities

This policy covers Windows releases of Agent Skills Installer distributed as `AgentSkillsInstaller-win-x64.exe`. The release notes identify which builds are signed.

Aaron Dimac ([@AaronDimac](https://github.com/AaronDimac)) is the project committer, reviewer, and signing approver. The maintainer reviews changes from outside contributors before merging and uses multifactor authentication for GitHub and SignPath.

## Release signing

The [manual release workflow](../.github/workflows/installer-release.yml) builds the installer from the public `main` branch on GitHub-hosted runners. Each release signing request requires manual maintainer approval. Before creating a release draft, the workflow verifies the signed EXE, generates checksums from the final files, and creates GitHub build attestations for the release assets.

## Privacy and removal

Agent Skills Installer sends no telemetry. Settings, remembered workspace and project paths, installation requests, logs, and backups are stored locally under `%LOCALAPPDATA%\AgentSkillsInstaller`. Release checks and downloads contact GitHub. Optional dependency installation may contact the relevant download or package service. The wizard shows planned installation changes before applying them. See [installer data and network use](../tools/installer/README.md#updates-customization-and-recovery).

The [removal guide](installation.md#remove-portable-skills) explains how to remove managed skills and which project changes or optional dependencies require separate cleanup.
