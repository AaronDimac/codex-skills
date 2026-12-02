# Add a plugin or skill

Use this guide to make a new capability discoverable by the marketplace, desktop wizard, and portable installer. Work in a branch of a trusted checkout. This example adds an instruction-only, read-only `review-notes` plugin; it does not need Unity or any project setup adapter.

## Create the portable skill

Create this layout under the repository root:

```text
plugins/review-notes/
  .codex-plugin/plugin.json
  README.md
  skills/review-notes/
    SKILL.md
    agents/openai.yaml
```

Plugin and skill names use lower-case words separated by hyphens. They may differ, but skill names must be unique across the repository. To add a skill to an existing plugin, create another directory under that plugin's `skills/`, update its README and version, and reuse its existing marketplace entry.

Put this in `skills/review-notes/SKILL.md`:

```markdown
---
name: review-notes
description: Review supplied project notes for missing decisions, unclear ownership, and follow-up questions. Use when asked to review notes without editing them.
---

# Review notes

Read the notes identified by the user. If their location is unclear, ask for it.
Report unresolved decisions, unclear owners, and concrete follow-up questions.
Cite the relevant note locations. Do not invent missing facts or edit files.
```

Put this in `skills/review-notes/agents/openai.yaml`:

```yaml
interface:
  display_name: "Review Notes"
  short_description: "Review project notes for gaps and follow-ups"
  default_prompt: "Use $review-notes to review these project notes."
policy:
  allow_implicit_invocation: true
```

Keep instructions focused on when to use the skill and how to perform its task. Add `references/` for detailed contracts or examples, `scripts/` for executable helpers, and `assets/` for runtime payloads only when needed. Use skill-relative paths within the [packaging boundaries](../CONTRIBUTING.md#repository-structure).

## Add plugin metadata and catalog entry

Put this in `.codex-plugin/plugin.json`, replacing the author and repository values for your fork:

```json
{
  "name": "review-notes",
  "version": "0.1.0",
  "license": "MIT",
  "description": "Review project notes for missing decisions and follow-up questions.",
  "author": { "name": "Your Name" },
  "repository": "https://github.com/AaronDimac/codex-skills",
  "skills": "./skills/",
  "interface": {
    "displayName": "Review Notes",
    "shortDescription": "Review project notes for gaps and follow-ups.",
    "capabilities": ["Read"]
  }
}
```

The repository validator requires a numeric `major.minor.patch` version and a nonempty, unique subset of `["Read", "Write"]` capabilities. Declare the plugin's actual behavior: use `["Read"]` for read-only workflows and `["Read", "Write"]` for workflows that also edit user content, such as the [Documentation plugin](../plugins/documentation/README.md). The terminal menu searches the skill ID and the manifest description. The wizard displays the manifest title and description. Use a description that tells users what they can do with the plugin.

Append the following object to the existing `plugins` array in [`.agents/plugins/marketplace.json`](../.agents/plugins/marketplace.json), preserving the other entries and valid JSON commas:

```json
{
  "name": "review-notes",
  "source": { "source": "local", "path": "./plugins/review-notes" },
  "policy": { "installation": "AVAILABLE", "authentication": "ON_INSTALL" },
  "category": "Developer Tools"
}
```

Write the plugin's `README.md` with its purpose, prerequisites, installation command, a first-use prompt and expected result, customization/update behavior, and any limitations. Link to the [shared installation guide](installation.md) for provider paths and lifecycle behavior. Add a row to the root [Available plugins](../README.md#available-plugins) table so users can find it.

## Decide whether project setup is needed

An instruction-only plugin can omit `installation.json`. The wizard can discover it from the catalog and manifest without a descriptor. For a plugin that declares the current Windows installation requirements but needs no project adapter, the optional descriptor is:

```json
{
  "schemaVersion": 1,
  "platforms": ["windows-x64"],
  "minimumPowerShellVersion": "7.6"
}
```

The descriptor validator accepts a nonempty, unique subset of `windows-x64`, `linux-x64`, and `osx-arm64`; declare only platforms supported by the plugin. Project setup currently accepts only `kind: "unity"`. The desktop wizard still requires `windows-x64`. The Unity descriptor names a skill-owned installer script, exporter source, and dependency contract; see the [existing descriptor](../plugins/unity-scene-context/installation.json). Its paths are relative to the plugin root and must stay inside it.

Other project setup kinds need implementation and tests in the adapter and wizard before they can be declared. The direct terminal installer's combined Unity options are specifically wired to `unity-scene-context`; adding a descriptor alone does not extend those options. Document a separate manual setup path for a new skill until its adapter exists. Do not copy Unity hooks into an unrelated skill.

## Validate and try the skill

Run `pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -List` from the checkout root to check that the terminal installer discovers the new skill and its description. An instruction-only skill needs no installer code changes. The wizard discovers catalog entries from the marketplace file.

Run the [plugin packaging checks and skill validator](../CONTRIBUTING.md#verification) against `plugins/review-notes/skills/review-notes`. If you use `skill-creator` to scaffold the skill, still check the generated files against this repository's manifest and catalog requirements.

Test installation into a new, disposable workspace rather than your normal user skill directory:

```powershell
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('review-notes-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 `
  -Name review-notes -Provider Agents -Scope Workspace -RepoRoot $fixtureRoot -WhatIf
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 `
  -Name review-notes -Provider Agents -Scope Workspace -RepoRoot $fixtureRoot
Test-Path (Join-Path $fixtureRoot '.agents/skills/review-notes/SKILL.md')
```

Expect `True`. A warning about missing Git excludes is expected for this non-Git fixture. Open the fixture in a compatible client, create a small notes file, and ask it to use `review-notes` on that file. Confirm it identifies gaps with source locations and leaves the notes unchanged. File checks alone do not establish client invocation behavior.

Preview and then test removal using the same workspace:

```powershell
pwsh -NoProfile -File ./scripts/uninstall-agent-skill.ps1 `
  -Name review-notes -Provider Agents -Scope Workspace -RepoRoot $fixtureRoot -WhatIf
pwsh -NoProfile -File ./scripts/uninstall-agent-skill.ps1 `
  -Name review-notes -Provider Agents -Scope Workspace -RepoRoot $fixtureRoot
```

Confirm that uninstall removed the recorded files and installation metadata. To check preservation, repeat the fixture with a customized managed file and an extra local file in the installed skill directory. Both should survive uninstall. Use a Git fixture to verify removal of installer-added exclusions. Remove the disposable workspace when finished. Before publishing installer changes, also test refusal to overwrite a differing file, explicit replacement, and repeated installation. Run the [checks appropriate to the changed components](../CONTRIBUTING.md#verification).

The wizard's **Select local checkout…** route should list the new skill after catalog registration. Existing release bundles remain unchanged; publish a new bundle to distribute it through downloads. Follow the [release guide](../tools/installer/README.md#verify-and-publish-a-release-manually) when ready to ship.
