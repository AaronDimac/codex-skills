# WPF on Windows 11

Linked Microsoft documentation establishes API behavior and accessibility guidance. Implementation choices and suggested starting values below are design judgments, not certification requirements. Check the project's target .NET/WPF version. WinUI XAML properties, resources, and defaults are not automatically available in WPF.

## Controls, typography, and layout

Use existing resources and standard WPF controls before adding templates. Preserve keyboard and automation behavior when changing templates. See [WPF controls](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/controls/).

Use Grid Auto/star sizing, content-driven heights, wrapping, and alignment instead of absolute positioning. Keep navigation outside scrollable content. Choose practical minimum dimensions that fit the work area; permit resizing/scrolling when content or scaling requires it. Avoid jumping window dimensions between pages. See [automatic layout](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/use-automatic-layout-overview).

Retain established fonts and spacing. For an unstyled app, Segoe UI, approximately 14 device-independent units for body text, a modestly larger semibold heading, and consistent 8/16-unit spacing are starting points to test, not rules. Prefer sentence case and aligned labels. [Windows 11 typography](https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography) describes Segoe UI Variable; do not assume WinUI font resources or variable-font behavior transfer unchanged to WPF.

WPF uses device-independent units, but this does not prove per-monitor scaling works. Inspect framework, manifest, DPI awareness, and interop before changes. Test monitor transitions. The [WPF DPI article](https://learn.microsoft.com/en-us/windows/win32/hidpi/declaring-managed-apps-dpi-aware) includes historical examples; do not add its legacy helper library to modern projects without an established need.

## Binding, commands, and responsiveness

Bind selections and operation state using existing view models/notifications where present. Verify DataContext, property notifications, binding mode, and UpdateSourceTrigger. TextBox edits may update only on focus loss by default; ensure validation and execution use the current value. Retain existing validation patterns with actionable feedback. See [data binding](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/data/).

Use existing ICommand implementations where appropriate. CanExecute reflects validity/busy state and updates when these change. ICommand does not itself provide asynchronous execution or prevent concurrency; guard the operation entry point. Do not introduce a command library for a few handlers. See [commanding](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/commanding-overview).

Await asynchronous I/O. Avoid Wait, Result, synchronous downloads, and installer waits on the dispatcher. Move CPU-bound or unavoidable blocking work off the UI thread appropriately; async alone does not do that. Marshal UI changes via the existing dispatcher/context, observe failures, handle exceptions at the UI boundary, and use existing cancellation mechanisms. Avoid fire-and-forget provisioning. See [threading](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/advanced/threading-model).

## Keyboard and screen readers

Support all actions without a pointer. Maintain logical Tab/Shift+Tab order, visible focus, sensible initial focus, access keys where useful, and standard Space/Enter behavior. Default buttons must not cause unsafe commitment during editing. Route Escape through real cancellation logic rather than unconditionally closing busy windows.

Use Label.Target and access-key text where appropriate. Expose accessible names, roles, values, errors, and status through UI Automation. Prefer built-in automation peers. Set AutomationProperties.Name, LabeledBy, HelpText, or ItemStatus where needed without redundant announcements. Use supported automation/live-region notifications for meaningful asynchronous updates; verify with Narrator. Changed text alone does not prove an announcement. Avoid announcing every progress tick or stealing focus for status updates. See [WPF automation properties](https://learn.microsoft.com/en-us/accessibility-tools-docs/items/wpf/control_automationproperties) and [UI Automation best practices](https://learn.microsoft.com/en-us/dotnet/framework/ui-automation/accessibility-best-practices), whose examples originate in .NET Framework.

## Contrast and user settings

Use text as well as color for status. Preserve focus visibility, disabled-state readability, and contrast for errors/links. Microsoft's [Windows accessibility guidance](https://learn.microsoft.com/en-us/windows/apps/develop/accessibility) calls for keyboard operation, programmatic access, and text contrast of at least 4.5:1 for normal text or 3:1 for large text. Ordinary small headings are not automatically large text.

Respect [Windows contrast themes](https://learn.microsoft.com/en-us/windows/apps/design/accessibility/high-contrast-themes). Retain standard WPF theme behavior or appropriate paired SystemColors brush keys via DynamicResource to support runtime changes. See [WPF system brushes](https://learn.microsoft.com/en-us/dotnet/desktop/wpf/graphics-multimedia/how-to-paint-an-area-with-a-system-brush). Do not paste WinUI ThemeResource/ThemeDictionaries into WPF. Test actual templates: native controls with hardcoded overrides may still be inaccessible. Fix affected brushes without introducing a new theming system.
