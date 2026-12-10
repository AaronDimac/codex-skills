# Provisioning states and user control

Map these UX recommendations onto real application capabilities; they do not require a state-machine framework.

## Detection

Automatically run nonmutating checks where possible. Use explicit text states, with icons/color as reinforcement:

| State | Meaning and action |
| --- | --- |
| Checking | No conclusion yet; explain a slow check. |
| Satisfied | Compatible and available; no action needed. |
| Missing | Not found; offer installation or an actionable locate option. |
| Incompatible | Found but unsuitable; explain the practical mismatch and remedy. |
| Unverified | Failed/skipped/inconclusive check; offer retry or manual verification. |

Never equate unknown with missing or satisfied. Show practical conclusions before raw versions; expose exact versions when they explain compatibility or help support. Distinguish required blockers from optional components. Recheck affected results after correction. Never silently replace, downgrade, or uninstall working software.

## Execution

Before commitment, identify resources and relevant effects: destination, download size if known, machine-wide changes, elevation, and restart if applicable. Do not invent size, time estimates, or guarantees.

Distinguish downloading, verifying, installing, and configuring when implemented. Never claim nonexistent verification. Show measured progress such as transferred bytes; use indeterminate progress when a reliable fraction is unavailable. Label phase-specific percentages. Download at 100% is not setup complete; do not combine unequal phases with arbitrary weights. Microsoft distinguishes [determinate and indeterminate progress](https://learn.microsoft.com/en-us/windows/apps/develop/ui/controls/progress-controls); use WPF controls rather than copying WinUI code.

Keep status concise. Put raw commands, stack traces, and detailed logs behind an optional action. Keep one active operation per conflicting resource: disable the action promptly and guard its execution entry point against rapid clicks and keyboard reentry. UI disabling alone does not guarantee exclusivity. See [WPF implementation](wpf-guidelines.md).

## Permissions

Request administrator rights only for operations requiring them; keep ordinary detection/configuration unelevated where supported. Explain the affected system change and reason before UAC when practical. Treat refusal as a recoverable outcome with retry or exit. Do not weaken privilege boundaries to simplify presentation.

## Errors and recovery

Explain what failed, its effect on the overall goal, and the corrective action. Offer retry for recoverable failures, revalidating actual state first. Preserve successful work where safe; do not restart unrelated steps. Distinguish optional failures from required blockers and report partial completion honestly.

For unrecoverable failures, explain the external remedy and useful exit. Offer technical details/error codes/logs separately; keep necessary recovery instructions visible. Avoid credentials and secrets in logs. Do not promise resumability, retry safety, or persistence across restarts unless implemented. Reconcile actual system state after an interrupted installer before repeating side effects.

## Cancellation and closing

Allow cancellation at safe boundaries. Show Cancelling until underlying work settles; requesting cancellation is not proof it stopped. Explain noninterruptible phases and when control returns. Do not kill an installer solely to make Cancel immediate.

Route Cancel, Escape, title-bar Close, and Alt+F4 consistently. Confirm abandonment only for meaningful consequences. Distinguish stopping, closing, and supported rollback. Never promise undo without implementation. Report retained downloads, installed components, and pending cleanup after partial completion.

## Results

Report succeeded, partially succeeded, failed, or cancelled from observed outcomes, not merely absence of an exception. Include actionable next steps only: retry a required component, open the configured tool, or restart if required. Explain what remains before the environment is usable. Avoid decorative congratulations; do not auto-close before users understand a partial or failed result.
