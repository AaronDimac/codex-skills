# Windows wizard UX

Make one overall task clear and easy to complete. Prioritize predictable navigation, useful feedback, and low cognitive load. Explicit user requirements and project constraints take precedence.

Give each page a necessary decision, action, or result. Detect prerequisites and choose safe defaults; ask only for decisions the application cannot reliably make. Use short headings, plain language, consistent navigation, and an identifiable primary action. Preserve required consent and useful results.

Target Windows 11 and respect the existing WPF architecture and working installation logic. Prefer native controls and existing project patterns; do not introduce WinUI migration, control libraries, elaborate themes, or new architectural layers merely for this skill. Separate UI handling from long-running operations; use MVVM when it improves maintainability. Accessibility, truthful status, and safe recovery are part of the workflow.

Inspect the code, navigation, provisioning behavior, and tests relevant to the request. Before changing shared behavior, trace affected callers. Establish actual cancellation, retry, rollback, and elevation behavior when relevant. Identify usability, accessibility, and recovery issues and consult only the relevant references. Propose the smallest effective changes; implement them when requested, using existing patterns. A review alone calls for findings, not a rewrite.

Validate the changes and relevant edge cases using available checks and UI inspection where appropriate. Report checks actually performed and unresolved limitations; do not claim untested accessibility, DPI, cancellation, or rollback behavior works. These defaults are design judgments, not Windows template requirements; Microsoft's wizard guide dates its visuals to Windows 7.

## References
- Navigation and page decisions: references/wizard-flow.md.
- Detection, execution, recovery: references/provisioning-states.md.
- WPF layout and accessibility: references/wpf-guidelines.md.
- Reviews and validation: references/ux-review-checklist.md; apply relevant checks only.
