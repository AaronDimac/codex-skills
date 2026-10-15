# Contributing

This repository is an opt-in marketplace of independently installable plugins. See the [Unity Scene Context guide](plugins/unity-scene-context/README.md) for user setup; repository structure and verification requirements are documented below.

## Repository structure

- Put each plugin under `plugins/<plugin-name>/`, with a required `.codex-plugin/plugin.json` manifest.
- Put skills under `plugins/<plugin-name>/skills/<skill-name>/`. Keep provider-neutral instructions, references, scripts, and runtime payloads together inside the skill directory.
- Reserve plugin-root `scripts/` and `assets/` for packaging or thin compatibility adapters.
- Add every published plugin to `.agents/plugins/marketplace.json`. Use lower-case, hyphenated plugin names and version each plugin independently.

Prefer one plugin per independently installable capability. Use the `skill-creator` skill to scaffold and validate skills, and a plugin creation tool when available. Do not commit generated project context, credentials, caches, developer-specific installation paths, or project-specific outputs.

## Local customization

Edit your cloned plugin and rerun its installer. Keep personal changes on a local branch or fork; installers must refuse to overwrite differing files unless the caller explicitly passes a force option.

If a customization should benefit the shared baseline, submit it as a pull request. Unity exporter files are locally excluded by default: remove the intended exporter exclusion from Git's resolved local exclude file before committing those files. Keep generated `Library/AgentContext/` data local.

Reinstall the Codex plugin and start a new thread after changing skill instructions.

## Verification

- Run the skill validator for every changed `SKILL.md`.
- Run `python tests/validate-plugins.py` for every changed plugin.
- Test installation script changes against an isolated fixture before publishing.
- For Unity Editor code changes, perform a Unity-generated C# project build or an Editor compilation check.

Local regression testing and CI use the exact PowerShell version in [tests/toolchain.json](tests/toolchain.json), currently **7.6.6**. Install the [Windows x64 MSI for that version](https://github.com/PowerShell/PowerShell/releases/download/v7.6.6/PowerShell-7.6.6-win-x64.msi), restart your terminal, and run:

```powershell
pwsh -NoProfile -File ./tests/run-regression.ps1
```

The runner checks the toolchain and runs every automated suite in a fresh process under the same executable. Tests require Git, Python 3, and the Windows .NET Framework C# compiler for disposable CLI fixtures; runtime helpers do not require that compiler. CI downloads the pinned PowerShell archive and verifies its published SHA-256 checksum. Toolchain updates must change the pin and pass this runner locally and in CI.

## Unity Scene Context development

The [desktop installer guide](tools/installer/README.md) covers building, fixture tests, release assets, and manual release acceptance. Installer changes must preserve customization protection and existing script entry points. Run its .NET core tests and WPF build in addition to the shared regression runner.

The [skill](plugins/unity-scene-context/skills/unity-scene-context/SKILL.md) and its [bundled exporter](plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext/) implement one request contract. Update both together when changing operation or field names. Provider manifests remain packaging adapters around that portable workflow.

Use [unity-cli-release-review](.agents/skills/unity-cli-release-review/SKILL.md) for read-only comparisons of official CLI releases against the recorded baseline.

The manual transport benchmark compares separate launches with `unity shell --protocol ndjson`, using five warm-ups and twenty measured sequences including startup/shutdown:

```powershell
python tests/unity-cli-benchmark.py --cli <absolute-executable>
```

Add `--project <absolute-project> --editor` only for an existing connected Editor. The benchmark never opens an Editor or installs Pipeline. Run its isolated transport cleanup checks with:

```powershell
pwsh -NoProfile -File tests/unity-cli-benchmark.tests.ps1
```

The release-review skill and benchmark are excluded from installation; the benchmark is also excluded from ordinary regression execution.
