# Contributing

This is the maintainer entry point for development setup, repository architecture, and verification. For a worked packaging example, follow [Add a plugin or skill](docs/adding-plugins.md). User setup belongs in the [shared installation guide](docs/installation.md) and each plugin's README.

## Set up a development checkout

Use Windows x64, Linux x64, or macOS ARM64 with Git, Python 3, the .NET 10 SDK, and the exact PowerShell version in [tests/toolchain.json](tests/toolchain.json). Regression fixtures compile temporary native apphosts using [tests/fixture-compiler.psm1](tests/fixture-compiler.psm1); runtime helpers need no additional SDK. Desktop installer and Unity Editor prerequisites belong to their [component-specific checks](#verification).

```powershell
git clone https://github.com/AaronDimac/codex-skills.git
cd codex-skills
git switch -c my-first-change
```

Run the [shared regression runner](#verification) from this checkout's root. Successful setup ends with `All regression suites and repository checks passed.` Use disposable workspaces for manual installation checks so your installed skills and real projects remain independent of development fixtures.

## Repository structure

| Location | Responsibility |
| --- | --- |
| [`.agents/plugins/marketplace.json`](.agents/plugins/marketplace.json) | Published plugin names and local source paths; input to wizard discovery and release packaging |
| `plugins/<plugin>/.codex-plugin/plugin.json` | Codex metadata, independent plugin version, and skills directory |
| `plugins/<plugin>/skills/<skill>/SKILL.md` | Portable agent instructions and invocation guidance |
| Skill `references/`, `scripts/`, `assets/` | Contracts, local helpers, and runtime payloads shipped with the skill |
| Skill `agents/openai.yaml` | Codex presentation and implicit invocation policy |
| Plugin `installation.json` | Optional wizard descriptor; see [project setup authoring](docs/adding-plugins.md#decide-whether-project-setup-is-needed) |
| Plugin-root `scripts/`, `assets/` | Packaging or thin compatibility adapters |
| [`scripts/`](scripts/) | Portable install/uninstall, shared file planning, and structured wizard adapter |
| [`tools/installer/`](tools/installer/) | WPF desktop UI, release/download services, and bundle build |
| [`tests/`](tests/) | Packaging validation, isolated installer/client/parser tests, and manual integration checks |
| [`.github/workflows/checks.yml`](.github/workflows/checks.yml) | Lightweight plugin packaging validation on pull requests and pushes to `main` |
| [`.github/workflows/windows.yml`](.github/workflows/windows.yml) | Manually triggered Windows regressions, desktop installer build, and core tests |
| [`.github/workflows/portability.yml`](.github/workflows/portability.yml) | Manually triggered Linux x64/macOS ARM64 regressions; macOS case-sensitive volume checks |
| [`.agents/skills/unity-cli-release-review/`](.agents/skills/unity-cli-release-review/SKILL.md) | Maintainer-only CLI review workflow; excluded from published skills |

Prefer one plugin per independently installable capability. A plugin is the versioned packaging unit and can contain several portable skills. Marketplace installation selects a plugin; portable installation selects a skill. See the [authoring guide](docs/adding-plugins.md) for naming, manifests, and catalog registration.

The wizard discovers catalog entries, reads manifests and optional descriptors, then calls the [structured installer interface](tools/installer/README.md#structured-installer-interface). Keep provider-neutral runtime dependencies inside the skill directory: portable installation does not copy neighboring plugins or repository-root files. Release bundles contain published plugins, installer scripts, and selected root files; maintainer-only skills and test suites other than the toolchain pin are excluded.

## Local customization

Keep personal changes on a local branch or fork, and follow the [shared update and customization workflow](docs/installation.md#update-and-preserve-customizations) to refresh installed copies.

If a customization should benefit the shared baseline, submit it as a pull request. In a target Unity project, installed exporter files are locally excluded by default: remove the intended exporter exclusion from Git's resolved local exclude file before committing those files. The bundled exporter source in this repository is tracked normally. Keep generated `Library/AgentContext/` data local.

## Verification

| Change | Required checks |
| --- | --- |
| Documentation | Check claims against source, local links and anchors, fenced examples, and `git diff --check`; validate changed plugin packaging |
| Plugin packaging | Run `python tests/validate-plugins.py`; it checks manifests, catalog paths, skill frontmatter/reference paths, invocation policy, and optional descriptors |
| `SKILL.md` | Also run the [skill validator](#skill-validation) for every changed skill |
| Installer scripts or runtime helpers | Run the shared regression runner below; test installation changes against isolated fixtures before publishing |
| Desktop installer | Also run the [desktop development checks](tools/installer/README.md#build-and-run-from-source) |
| Unity Editor C# | Also perform a Unity-generated project build or real Editor compilation check; see [Unity development](#unity-scene-context-development) |
| Release assets | Follow the [manual build and acceptance workflow](tools/installer/README.md#verify-and-publish-a-release-manually) |

The shared runner uses the exact pinned PowerShell version and launches each suite in a fresh process under the same executable:

```powershell
pwsh -NoProfile -File ./tests/run-regression.ps1
```

The runner also checks whitespace and plugin packaging. Real Unity Editor checks and the CLI transport benchmark have separate commands below. The manual GitHub regression workflows download the pinned PowerShell archive and verify its published SHA-256 checksum. Toolchain updates must change the pin and pass the runner locally and in CI.

GitHub runs only packaging validation automatically, on pull requests and pushes to `main`. Run the full regressions locally with the command above or choose **Run workflow** on [Windows regression](.github/workflows/windows.yml) for the Windows suite, WPF build, and desktop installer core tests.

Contributors making changes for macOS or Linux must manually run the shared regression command above on each OS their change targets before submitting a pull request, and report the OS and results in the pull request description.

The [macOS and Linux regression workflow](.github/workflows/portability.yml) is manual-only. Dispatch it on the contribution branch to run both Linux x64 and macOS ARM64 jobs, including the case-sensitive filesystem checks. If you cannot dispatch workflows in the repository, ask a maintainer to run it for your branch.

### Skill validation

Run the installed `skill-creator` skill's `scripts/quick_validate.py` against each changed skill directory. The repository does not vendor this validator; it needs Python and PyYAML in your configured environment. Replace the validator path and, for other skills, the example skill path:

```powershell
$skillValidator = '<absolute-path-to-skill-creator>/scripts/quick_validate.py'
python $skillValidator ./plugins/unity-scene-context/skills/unity-scene-context
```

Plugin and skill validation do not test agent behavior. Verify invocation and expected results in the intended client separately.

## Unity Scene Context development

Start with the [plugin README](plugins/unity-scene-context/README.md), follow its named script into the skill's `scripts/`, and inspect matching tests before changing behavior. The [request contract](plugins/unity-scene-context/skills/unity-scene-context/references/request-contract.md) defines live inspection; the [serialized analysis contract](plugins/unity-scene-context/skills/unity-scene-context/references/serialized-analysis-contract.md) defines saved analysis. Plugin, live schema, saved-analysis, and CLI dependency contract versions are separate values.

The [skill](plugins/unity-scene-context/skills/unity-scene-context/SKILL.md) and its [bundled exporter](plugins/unity-scene-context/skills/unity-scene-context/assets/unity/Editor/AgentContext/) implement one request contract. Update both together when changing operation or field names. Provider manifests remain packaging adapters around that portable workflow.

Extend Editor projections using the [projection provider example](plugins/unity-scene-context/skills/unity-scene-context/references/projection-provider-example.md). For a disposable bridge integration and compilation check, use an installed, licensed Editor:

```powershell
pwsh -NoProfile -File ./tests/unity-scene-context.editor.ps1 `
  -EditorPath '<absolute-path-to-Editor-executable>' -EditorVersion '<installed-editor-version>'
```

This launches the Editor against its own temporary project. Windows Editor verification is required for exporter changes. Native macOS/Linux verification remains a follow-up gate for promoting live workflows from experimental: check project installation, domain reload/readiness recovery, discovery/details, related sessions, and artifact cleanup.

CI sets `USC_CASE_SENSITIVE_ROOT` to a temporary Linux directory or a mounted case-sensitive macOS volume. Set it locally to exercise case-distinct project discovery; otherwise that volume-specific check is reported as skipped.

PowerShell fixture tests alone do not establish Unity API compatibility. Do not aim batch mode at an already-open project.

The saved-asset regression suite runs offline by default, regardless of Unity CLI installations on the host. To additionally verify a real CLI against disposable Git fixtures, pass its executable explicitly:

```powershell
pwsh -NoProfile -File ./tests/unity-serialized-context.ps1 -UnityCliPath '<absolute-path-to-CLI-executable>'
```

This integration run requires validated diff, conflict inventory, explanation, and identity matching; an offline fallback fails those checks.

Use [unity-cli-release-review](.agents/skills/unity-cli-release-review/SKILL.md) for read-only comparisons of official CLI releases against the recorded baseline.

The manual transport benchmark compares separate launches with `unity shell --protocol ndjson`, using five warm-ups and twenty measured sequences including startup/shutdown:

```powershell
python tests/unity-cli-benchmark.py --cli '<absolute-executable>'
```

Add `--project <absolute-project> --editor` only for an existing connected Editor. The benchmark never opens an Editor or installs Pipeline. Run its isolated transport cleanup checks with:

```powershell
pwsh -NoProfile -File tests/unity-cli-benchmark.tests.ps1
```

The release-review skill and benchmark are excluded from installation; the benchmark is also excluded from ordinary regression execution.

The separate [agent benchmark launcher](plugins/unity-scene-context/skills/unity-scene-context/references/benchmark.md) is bundled with the skill. The shared runner includes `tests/unity-context-benchmark.ps1` and `tests/unity-workflow-benchmark.ps1` for offline fixture coverage. Run `pwsh -NoProfile -File ./tests/unity-live-evidence.ps1` separately to check compact live callback fileIDs and status-token reuse against a fake bridge. Real model sessions consume Codex usage and are run manually. The agent benchmark does not replace the CLI transport benchmark or Editor integration tests.

For one billable task pair with a disposable Windows Editor project, run `pwsh -NoProfile -File tests/unity-context-benchmark.live.ps1 -EditorPath '<Editor-executable>' -EditorVersion '<installed-version>'`. This compiles and saves only its own fixture, installs a portable skill there, launches its own Editor, and shuts that Editor down afterward. It retains the fixture and reports under the temporary directory without touching an already-open project.

## Prepare a pull request

Review `git diff` and `git status` for unintended files. Keep generated project context, credentials, caches, build outputs, and machine-specific paths out of commits. Update the documentation nearest the changed contract and link to it instead of duplicating it. Report checks actually run, their results, and unavailable Editor/client verification.

Plugins are versioned independently in their manifests. The desktop installer has its own release version and workflow; use the [release guide](tools/installer/README.md#verify-and-publish-a-release-manually) for packaging and publication. Do not hand-edit generated catalogs or bundles.
