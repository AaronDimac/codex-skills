# Flow and decisions

These are design judgments for provisioning workflows, not a mandatory page sequence.

## Page necessity

For each page, identify the decision, necessary action, or useful result. If removing it changes none of understanding, control, or safety, remove it or fold useful content into the relevant page. Do not compress unrelated decisions into a dense page merely to reduce page count.

A possible flow is detection, configuration if needed, execution, and results. Checks can run inline; satisfied prerequisites need not force a Next click. A short flow may work better as one dialog. Keep results visible after asynchronous work even when a separate completion page is unnecessary.

Use review/confirmation when consequences warrant it: replacement of software, machine-wide changes, substantial downloads, costly or irreversible actions. Put the explanation at the commit point where possible. Preserve required licenses, consent, and security decisions.

## Content and configuration

- Use a heading describing the purpose, then only enough explanation to act. Avoid repeating headings in body text or exposing internal stage names.
- Group related settings with visible labels. Choose recommended values supported by the application and explain consequential defaults beside the choice.
- Put optional expert settings in an accessible disclosure such as an existing Expander. Keep required settings and consequential information visible. Expand any section containing a validation error.
- Validate with the problem and correction beside the input. Explain unavailable primary actions visibly, not solely in disabled-control tooltips.
- Preserve valid selections through Back/Next. Explain and revalidate dependent choices invalidated by an upstream change. Prevent stale asynchronous checks from overwriting newer selections.

## Navigation

Keep controls anchored consistently using the project's established desktop ordering. Use Next for navigation and specific verbs such as Download or Install for commitment. Do not hide installation behind Next. Give secondary actions less emphasis while retaining contrast.

Back returns to the previous relevant visited page without replaying operations. Invalidate obsolete branches after choices change. Repeated commitment must not accidentally reinstall completed work. Restrict navigation during work only where it conflicts with execution; explain the restriction.

Add a step indicator only when orientation benefits. Avoid sidebars for tiny flows and inaccurate totals in branching flows. Keep the window structure stable as content changes.

## Evidence and boundaries

[Microsoft's wizard guidance](https://learn.microsoft.com/en-us/windows/win32/uxguide/win-wizards) supports a single overall task, fewer unnecessary questions, coherent pages, preserved selections, meaningful commit labels, and selective summary pages. Its Windows 7 visuals, exact Back-button position, and historical page conventions are not current WPF requirements. The recommendations above apply those principles to provisioning.
