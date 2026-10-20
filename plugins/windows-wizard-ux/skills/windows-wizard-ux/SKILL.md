---
name: windows-wizard-ux
description: Design, implement, refactor, and review Windows 11 desktop setup and provisioning wizards in C# and WPF, including prerequisite detection, configuration, downloads, installation, and recovery. Use for these wizard workflows, not web onboarding or unrelated desktop UI.
---

# Windows wizard UX

Make one overall task easy to understand and complete. Prioritize clarity, low cognitive load, predictable navigation, and useful information over visual sophistication. Explicit user requirements and project constraints take precedence over these defaults.

## Working rules

- Give every page a meaningful purpose. Remove pages, controls, confirmations, and explanations that do not support a decision, action, or necessary feedback. Do not add steps to appear comprehensive.
- Detect prerequisites automatically; choose safe recommended defaults. Ask only for decisions the application cannot reliably make. Keep implementation details optional unless users can act on them.
- Use short descriptive headings, plain language, consistent navigation placement, and one immediately identifiable primary action.
- Target Windows 11 exclusively. Prefer existing project conventions and native WPF controls. Do not introduce WinUI 3 migrations, UI frameworks, control libraries, elaborate themes, animation, or decoration to satisfy this skill.
- Respect the existing architecture and working installation logic. Separate UI handling from long-running operations. Use MVVM when it meaningfully improves maintainability, without mandating it, a project structure, or new services/interfaces.
- Treat accessibility, truthful status, and safe recovery as part of the workflow.

These defaults are design judgments, not Windows template requirements. References distinguish Microsoft API behavior and accessibility guidance from recommendations. Microsoft's [wizard guide](https://learn.microsoft.com/en-us/windows/win32/uxguide/win-wizards) explicitly dates its visuals to Windows 7: retain useful interaction principles, never reproduce its visual chrome or title-bar navigation as Windows 11 requirements.

## Agent workflow

1. Inspect existing XAML, code-behind/view models, navigation, provisioning entry points, validation, resources, and relevant tests. Trace callers before changing shared behavior. Establish actual retry, cancellation, rollback, and elevation capabilities.
2. Identify the user's overall goal and required decisions. Evaluate each page for necessity and clarity, including redundant welcome/review/completion pages. Preserve required consent and useful results.
3. Identify usability, navigation, accessibility, and recovery problems. Read only the relevant references below.
4. Propose the smallest effective improvements. For simple changes, a short explanation suffices; do not require lengthy reports or design approval rounds.
5. Implement when requested using existing patterns; update affected callers and tests. A review alone calls for findings and proposed fixes, not an unsolicited rewrite.
6. Validate the resulting flow and relevant edge cases with existing checks, focused tests for new nontrivial logic, and UI checks where available. Distinguish source inspection from runtime verification.
7. Summarize changes, checks actually performed, and unresolved limitations. Never imply untested accessibility, DPI, cancellation, or rollback behavior works.

## Read as needed

- Page necessity, navigation, configuration: [wizard-flow.md](references/wizard-flow.md).
- Detection, execution, permissions, recovery, cancellation, results: [provisioning-states.md](references/provisioning-states.md).
- Implementation, layout, keyboard, assistive technology: [wpf-guidelines.md](references/wpf-guidelines.md).
- Reviews and final validation: [ux-review-checklist.md](references/ux-review-checklist.md); apply relevant criteria only.
