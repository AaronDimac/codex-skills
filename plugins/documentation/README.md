# Documentation

Write, improve, review, audit, and maintain software documentation using repository evidence. The skill covers READMEs, onboarding, guides, API references, architecture explanations, comments, and docstrings. It uses Diátaxis to choose an appropriate form for substantial documentation.

Across languages and frameworks, it prioritizes maintainer readability: discoverable setup, cohesive documents, clear ownership of authoritative details, purposeful repetition, and accuracy against implementation. Documentation usefulness matters more than file count.

## Installation

Use an Agent Skills-compatible client with access to the repository being documented. This instruction-only skill needs no runtime helpers or project setup. Its recommended scope is **User**, so it is available across the current account's projects. The portable terminal installer requires PowerShell 7.6+; see the [shared installation guide](../../docs/installation.md) for client destinations and other installation routes.

Open the [terminal menu](../../docs/installation.md#install-a-portable-skill), select **documentation**, choose your client, and accept **User** scope. For a scripted Codex installation, run these commands from the checkout root:

```powershell
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name documentation -Provider Codex -Scope User -WhatIf
pwsh -NoProfile -File ./scripts/install-agent-skill.ps1 -Name documentation -Provider Codex -Scope User
```

## First use

Start a new client session in the repository you want to document and ask:

> Use $documentation to update this repository's README onboarding instructions. Check the commands and prerequisites against the implementation and report what you verified.

Expect edits within the requested scope, including restructuring when useful, and a summary of checks and limitations. Broad improvement requests can reorganize the repository's documentation; narrow requests keep restructuring within the affected topics. The skill preserves useful context, repairs navigation, and chooses steps, tables, examples, or prose to fit the information. Detailed instructions have one canonical home, with concise summaries and contextual examples where they help readers.

For a review or audit request, expect findings with source locations and suggested corrections; a review alone does not authorize edits. The skill supports documentation work without changing application behavior.

## Updates and customization

The portable workflow lives in [SKILL.md](skills/documentation/SKILL.md). Follow the shared [update and customization guidance](../../docs/installation.md#update-and-preserve-customizations) and [removal instructions](../../docs/installation.md#remove-portable-skills).

## Evidence and limitations

The [20-run comparison](../../docs/benchmarks/documentation-real-repository-comparison.md) tested the full skill against a shorter prompt on five repository tasks. Both missed details, including installation scope. Check scope and defaults against the current installer before publishing.


The skill guides an agent; it does not install documentation generators or guarantee correctness. Verification depends on available repository evidence and tools. It reports unverified commands, assumptions, and inaccessible references. It is intended for documentation-focused requests rather than routine coding with incidental documentation edits.
