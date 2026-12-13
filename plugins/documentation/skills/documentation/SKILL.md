---
name: documentation
description: Write, improve, review, audit, and maintain software documentation grounded in repository evidence. Use for documentation-focused requests involving READMEs, onboarding, guides, API references, architecture explanations, comments or docstrings, and substantial documentation updates after implementation changes. Do not invoke for unrelated tasks or routine coding with only incidental documentation edits.
---

# Documentation

Use this workflow alongside repository instructions and global AGENTS.md; do not restate their general engineering principles in the output. Default to maintainers who know the language but are unfamiliar with this codebase, unless the request identifies another audience.

Optimize for documentation usefulness, not file count. Readers should be able to find relevant information, understand a cohesive document, identify where authoritative details belong, and trust that claims reflect the implementation. Practice DRY (Don't Repeat Yourself): repetition must serve a distinct reader need rather than create another independently maintained explanation.

## Establish scope and evidence

1. Inspect applicable instructions, relevant implementation, existing documentation, and nearby examples of documentation style. Identify languages, frameworks, manifests, documentation generators, and lint/build settings. Read enough callers and tests to understand observable behavior; do not infer a contract from a symbol name alone.
2. Determine the reader's question, desired outcome, scope, and current knowledge. Infer these from the request and repository when reasonable. Proceed on straightforward requests; ask only when missing information materially affects the result. Do not introduce an outline-approval gate unless requested.
3. Map the affected topics to their entry points and authoritative sources. Check README links, documentation indexes, and navigation configuration. Identify duplicate procedures, contracts, and configuration details across existing documentation as well as proposed additions. Use existing formats and locations as context, not constraints. Edit generator inputs rather than generated output when applicable.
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

## Organize for discovery and maintenance

- For repository entry points, default to brief orientation, applicable setup, and a first successful operation or verification before deeper maintenance, architecture, and reference material. Put the setup path there or link directly to its canonical guide. Keep task-specific pages ordered around their immediate reader need; an API reference does not need to begin with installation.
- Maintain a single authoritative source for each detailed procedure, contract, and configuration topic, with a clear home that maintainers can locate and update. Prefer maintained source artifacts or generated references for details they already express; document the usage and reasoning readers still need. Link to maintained external guidance for general language or framework setup, adding project-specific requirements locally.
- Allow concise summaries and contextual examples elsewhere when they help readers orient themselves or apply a concept. Cross-reference canonical details and avoid repeating substantial explanations or independently maintaining the same instructions. Keep documents independently useful: supply necessary local context and keep a procedure cohesive rather than scattering its steps across links.
- Autonomously create, merge, split, relocate, or delete documentation when it improves the requested topics. Broad documentation improvement requests permit repository-wide restructuring; narrow requests do not authorize unrelated reorganizations. Preserve unique useful information and terminology, repair affected references and anchors, and maintain navigation. Preserve historical design records as history rather than current guidance; remove confirmed obsolete content after checking for useful context and inbound links.

## Present information for comprehension

Choose the format that makes the information easiest to use; do not default to paragraphs or preserve an ineffective layout:

| Information | Presentation |
| --- | --- |
| Ordered actions | Numbered steps with commands near the action and observable success checks |
| Parallel requirements, options, or checks | Bullets with consistent phrasing |
| Comparable facts, configuration fields, or mappings | Tables when common columns make lookup easier |
| Commands, configuration, or usage | Focused fenced examples with the working directory and assumptions needed to use them |
| Reasoning, constraints, or conceptual context | Short connected prose under descriptive headings |
| Relationships, flows, or states | A focused diagram when it explains them more clearly than text, using the repository's supported format |

Keep sections cohesive and headings meaningful to readers looking for a task or answer. Do not mechanically turn all prose into lists, force complex explanations into tables, or duplicate a diagram's full contents in prose. Adapt formatting to the documentation renderer and comments or docstrings to their language toolchain.

## Make evidence-grounded changes

- Close the identified reader gap without speculative explanations. Preserve useful content and established technical conventions while improving organization and presentation where needed.
- For onboarding, verify prerequisites, working directory, configuration, setup, and the first successful operation. Link to maintained instructions for longer workflows.
- For API changes, inspect the change and affected callers; search for old names, signatures, defaults, and examples across documentation and source comments. Update affected contracts and migration guidance where needed, within the authorized scope.
- For comments and docstrings, inspect local conventions and toolchain requirements before choosing syntax or tags, including in unfamiliar languages. For example, use C# XML documentation or the repository's Python docstring style when applicable, without imposing either universally. Explain useful contracts, assumptions, side effects, failure behavior, invariants, or non-obvious reasoning. Remove misleading or redundant narration while preserving explanations of constraints and workarounds. Do not rename or refactor code merely to improve prose.
- During documentation-only work, do not change application behavior. Treat executable docstring examples, doctests, annotations, and compiler-recognized directives carefully. Report implementation defects separately; document uncertainty rather than repairing code outside scope.
- For reviews or audits, report concrete findings with locations, evidence, reader impact, and suggested corrections. Apply edits when requested; a review alone does not imply a rewrite.

## Verify and deliver

1. Recheck changed claims against implementation and supporting artifacts. Check examples for actual imports, symbols, parameter names, defaults, return values, and failure paths.
2. Use existing documentation checks where available. Validate commands and examples in an isolated or otherwise appropriate environment when practical; do not execute destructive, costly, or externally mutating examples merely to verify prose. Record what was actually run and its result. Static inspection is not an execution test.
3. Check local links, anchors, referenced paths, and navigation after edits or moves. Verify external references when practical; disclose inaccessible links. Check rendering or documentation builds when formatting or generated references warrant it.
4. Review the affected documentation set, including unchanged troubleshooting and other related guidance, for contradictions, stale statements, unsupported claims, unnecessary content, and unintended behavior changes. Check differences in defaults and scope across relevant entry points. Confirm that readers can find setup or their task, follow a cohesive document, and locate the authoritative details. Compare overlapping coverage: consolidate substantial duplication, and retain repetition only when it serves a distinct reader need. Check that restructuring preserved useful context and repaired navigation. Judge the result by usefulness and maintainability, not the number of files created or deleted.
5. Summarize the documentation changes and verification performed. Disclose unverified commands, assumptions, discrepancies, and limitations; never imply a check passed when it was skipped or unavailable.

## Foundations

Consult these sources when their guidance would resolve a writing or organization question; routine use does not require rereading them:

- [Diátaxis](https://diataxis.fr/): reader needs and documentation forms.
- [Google Documentation Best Practices](https://google.github.io/styleguide/docguide/best_practices.html): useful minimal documentation, maintenance with code, and canonical information.
- [Google developer documentation style guide: Lists](https://developers.google.com/style/lists): choosing lists and tables for the information being presented.
