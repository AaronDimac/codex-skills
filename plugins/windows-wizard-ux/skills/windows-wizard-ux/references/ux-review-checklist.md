# Focused UX review and validation

This is a design-review rubric, not a report template or accessibility certification. Apply relevant checks only. Report material findings with location, user impact, and the smallest correction; mark unavailable runtime checks unverified.

| Area | Observable acceptance criterion | Detail |
| --- | --- | --- |
| Purpose | Each page provides a necessary decision, action, or result; redundant pages are removed while required consent remains. | [Flow](wizard-flow.md) |
| Clarity | Purpose, decision, primary action, and consequences are understandable without logs or internal terminology. | [Flow](wizard-flow.md) |
| Navigation | Back/Next preserves edits; upstream changes revalidate dependent choices; revisiting does not replay side effects. | [Flow](wizard-flow.md) |
| Detection | All-satisfied, missing, incompatible, slow, and failed checks are distinct; unknown never appears as success. | [States](provisioning-states.md) |
| Execution | Phases reflect actual work, percentages are measured, repeated activation starts no duplicate operation. | [States](provisioning-states.md) |
| Recovery | Failure after earlier success preserves safe work; retry reconciles state; partial results and remaining blockers are explicit. | [States](provisioning-states.md) |
| Interruption | UAC refusal, cancellation boundaries, and closing during work produce honest stop/rollback status. | [States](provisioning-states.md) |
| Binding | Current edits reach validation/execution; CanExecute updates; slow work leaves UI responsive and failures observed. | [WPF](wpf-guidelines.md) |
| Accessibility | Complete the flow with Tab/Shift+Tab, access keys, Enter/Space, Escape, and Close; Narrator conveys purposes, errors, status, and results. | [WPF](wpf-guidelines.md) |
| Layout | Test small work areas, long/localized text, enlarged text, 100/150/200% scaling where available, monitor transitions, and contrast-theme changes while running. Critical text and actions remain reachable. | [WPF](wpf-guidelines.md) |

Select relevant edge cases: offline/timeout, corrupt download, unwritable destination, insufficient disk, installer failure, changed prerequisites, required restart, optional-component failure. Use safe fakes or existing test seams for costly/system-changing operations; do not install software merely to validate presentation.

For new nontrivial behavior, add a focused test of an observable invariant such as rejecting a second start while busy or preserving edits through navigation. Tests asserting XAML wording alone do not establish usability. Source inspection cannot establish focus, announcements, theme behavior, or DPI rendering; exercise the running app when available.
