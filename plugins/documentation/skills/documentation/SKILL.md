---
name: documentation
description: Write, improve, review, audit, and maintain software documentation grounded in repository evidence. Use for documentation-focused requests involving READMEs, onboarding, guides, API references, architecture explanations, comments or docstrings, and substantial documentation updates after implementation changes. Do not invoke for unrelated tasks or routine coding with only incidental documentation edits.
---

# Documentation

Use this workflow alongside repository instructions and global AGENTS.md; do not restate their general engineering principles in the output. Default to maintainers who know the language but are unfamiliar with this codebase, unless the request identifies another audience.

## Establish scope and evidence

1. Inspect applicable instructions, relevant implementation, existing documentation, and nearby examples of documentation style. Identify languages, frameworks, manifests, documentation generators, and lint/build settings. Read enough callers and tests to understand observable behavior; do not infer a contract from a symbol name alone.
2. Determine the reader's question, desired outcome, scope, and current knowledge. Infer these from the request and repository when reasonable. Proceed on straightforward requests; ask only when missing information materially affects the result. Do not introduce an outline-approval gate unless requested.
3. Choose the existing format and location that readers will find. Check README links, documentation indexes, and navigation configuration. Prefer improving a canonical page and linking to it over creating duplicate explanations. Edit generator inputs rather than generated output when applicable.
4. Identify evidence for consequential claims: implementation for current behavior; tests for exercised cases; schemas and signatures for interfaces; manifests and CI for supported commands and environments; design records or history for rationale. Distinguish intended contracts from observed behavior. When sources conflict, investigate and disclose the discrepancy rather than silently choosing the most convenient source. Do not invent historical intent or turn an apparent bug into a promised contract.

## Select the documentation form

For substantial documentation, use [Diátaxis](https://diataxis.fr/) to select the form by reader need:

| Reader need | Form | Writing and verification focus |
| --- | --- | --- |
| Learn through guided practice | Tutorial | Provide a bounded learning journey, prerequisites, concrete actions, and observable checkpoints; verify the complete path. |
| Accomplish a specific task | How-to guide | State the task and assumptions, give ordered actions and relevant decision points, and show how to recognize success. |
| Look up precise technical facts | Reference | Use consistent entries for applicable signatures, options, defaults, units, constraints, results, and errors; check each against authoritative artifacts. |
| Understand architecture or reasoning | Explanation | Describe relationships, constraints, alternatives, and trade-offs; distinguish evidenced rationale from inference. |

Keep each substantial section focused and cross-link supporting material. Do not require all four forms or impose a directory layout. A README can orient readers, provide a short entry path, and link to deeper material without being split mechanically. Do not classify inline comments or docstrings by Diátaxis.

## Make targeted changes

- Write only what closes the identified reader gap. Preserve useful content, terminology, anchors, and repository conventions. Avoid broad rewrites and speculative explanations.
- For onboarding, verify prerequisites, working directory, configuration, setup, and the first successful operation. Link to maintained instructions for longer workflows.
- For API changes, inspect the change and affected callers; search for old names, signatures, defaults, and examples across documentation and source comments. Update affected contracts and migration guidance where needed, within the authorized scope.
- For comments and docstrings, inspect local conventions and toolchain requirements before choosing syntax or tags, including in unfamiliar languages. For example, use C# XML documentation or the repository's Python docstring style when applicable, without imposing either universally. Explain useful contracts, assumptions, side effects, failure behavior, invariants, or non-obvious reasoning. Remove misleading or redundant narration while preserving explanations of constraints and workarounds. Do not rename or refactor code merely to improve prose.
- During documentation-only work, do not change application behavior. Treat executable docstring examples, doctests, annotations, and compiler-recognized directives carefully. Report implementation defects separately; document uncertainty rather than repairing code outside scope.
- For reviews or audits, report concrete findings with locations, evidence, reader impact, and suggested corrections. Apply edits when requested; a review alone does not imply a rewrite.

## Verify and deliver

1. Recheck changed claims against implementation and supporting artifacts. Check examples for actual imports, symbols, parameter names, defaults, return values, and failure paths.
2. Use existing documentation checks where available. Validate commands and examples in an isolated or otherwise appropriate environment when practical; do not execute destructive, costly, or externally mutating examples merely to verify prose. Record what was actually run and its result. Static inspection is not an execution test.
3. Check local links, anchors, referenced paths, and navigation after edits or moves. Verify external references when practical; disclose inaccessible links. Check rendering or documentation builds when formatting or generated references warrant it.
4. Review the diff for stale statements, duplication, unsupported claims, unnecessary content, and unintended behavior changes. Apply DRY (Don't Repeat Yourself) principles during review: when new documentation files were created, compare them with existing repository documentation and with one another for redundant coverage. Consolidate redundant new content into the appropriate existing documentation, preserve unique useful context, and remove unnecessary new files or replace repeated explanations with links. Update affected links and navigation after consolidation. Preserve historical design records as historical records rather than presenting them as current implementation guidance. Remove confirmed obsolete content only after checking whether inbound links or unique useful context need preserving.
5. Summarize the documentation changes and verification performed. Disclose unverified commands, assumptions, discrepancies, and limitations; never imply a check passed when it was skipped or unavailable.

## Foundations

Consult these sources when their guidance would resolve a writing or organization question; routine use does not require rereading them:

- [Diátaxis](https://diataxis.fr/): reader needs and documentation forms.
- [Google Documentation Best Practices](https://google.github.io/styleguide/docguide/best_practices.html): useful minimal documentation, maintenance with code, and canonical information.
- Approaches evaluated: [mcollina documentation](https://github.com/mcollina/skills/tree/main/skills/documentation) and [GitHub documentation-writer](https://github.com/github/awesome-copilot/tree/main/skills/documentation-writer). These informed reader/type selection and contextual consistency. This skill uses original instructions and intentionally omits their mandatory clarification, outline approval, and rigid formatting constraints.
