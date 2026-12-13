# Wizard design guide

## Edit in Visual Studio

Use the current [Visual Studio Community 2026](https://visualstudio.microsoft.com/vs/community/) release with **.NET desktop development**. Community is free for individual and open-source development. The [installer solution](AgentSkills.Installer.slnx) includes the WPF app and its core tests. Import the accompanying [Visual Studio workload configuration](.vsconfig) in Visual Studio Installer if the desktop workload is missing.

1. Open the solution and run **Build > Build Solution** once so the designer can load the sample data types and styles. Double-click [MainWindow.xaml](AgentSkills.Installer/MainWindow.xaml) under **AgentSkills.Installer**, then open **Design** or **Split**. If the design pane is missing, enable XAML Designer in [Visual Studio settings](https://learn.microsoft.com/visualstudio/ide/reference/xaml-designer).
2. Set the design zoom to **Fit all** if the window is cropped. Edit a layout property in XAML or use the designer's **Properties** and **Document Outline** panes. The artboard uses the light Fluent palette and sample skills, clients, paths, plan rows, and results. Design-time data uses the `d:` namespace, and the window skips installer startup and settings writes in design mode.
3. To preview Review or Results, temporarily change `d:SelectedIndex` on `Steps` from `0` to `1` or `2`. Keep the runtime `SelectedIndex` at `0`. Set `d:DesignWidth` and `d:DesignHeight` to `640` and `500` for a compact preview, then restore the preview defaults. Verify the responsive layout in the running app.
4. For real interaction, set **AgentSkills.Installer** as the startup project. Debug it with [XAML Hot Reload](https://learn.microsoft.com/visualstudio/xaml-tools/xaml-hot-reload) and the [Live Visual Tree](https://learn.microsoft.com/visualstudio/xaml-tools/xaml-live-preview). Use a disposable workspace when applying changes. Run the [packaged smoke test](README.md#verify-a-packaged-build) to check the actual EXE before release.

[Microsoft's WPF designer](https://learn.microsoft.com/en-us/visualstudio/xaml-tools/creating-a-ui-by-using-xaml-designer-in-visual-studio) can make direct layout edits. Review the resulting XAML and prefer Grid, DockPanel, and StackPanel layout over absolute coordinates.

## Design language

[WizardStyles.xaml](AgentSkills.Installer/WizardStyles.xaml) is the source for shared typography, section surfaces, and spacing. [App.xaml](AgentSkills.Installer/App.xaml) selects the Windows Fluent theme. Sizes below are in device-independent pixels (DIPs).

| Area | Rule |
| --- | --- |
| Typography | Segoe UI. Page titles use 26 DIPs, section headings 18, body text 14, and captions 12. Use semibold for headings and bold for the current step. Keep instructions and warnings at body size. |
| Color | Use the Windows Fluent palette in system mode. The default canvas is `#F3F3F3` in light mode and `#202020` in dark mode. Use the native card fill and stroke for grouped content, primary text for decisions, and secondary text for supporting details. Use the system accent for the primary footer action with black or white text chosen for contrast. |
| Status and contrast | Name the state in text such as **Keep**, **Update**, or **Activation pending**. Use dynamic Fluent brushes so light, dark, and contrast themes can supply colors. |
| Paths | Wrap editable and read-only paths without inserting line breaks. Show the Unity folder name above the full path. Keep destinations selectable and separate from version and action text. **Copy path** copies the original value. |
| Spacing | Use 4 DIPs for tight label and control relationships, 8 for related content, 12 between sections in a column, 16 for card padding or a column gutter, and 24 for the window inset. Cards use an 8-DIP corner radius. Footer buttons are at least 36 DIPs high. |
| Setup | Group skills with Unity options and clients with project location. Stack the groups below 824 DIPs of available page width. Show installation scope beside client selection. Keep sources, prerequisites, and expert settings in disclosures and open the prerequisite section when setup requires action. |
| Window and scrolling | Start at 1000 × 800 DIPs with a 640 × 500 minimum, capped to the work area at startup. Limit content to 1200 DIPs. Each page scrolls as a unit. Expanded details grow with their contents. Only open dropdowns own their own scrolling. |
| Review and results | Put each planned component and action on one row with the destination and details underneath. Keep replacements and recovery visible, technical output expandable, and navigation outside scrolling content. |

The step trail and anchored action placement take cues from [Figma's Dev Mode setup](https://mobbin.com/flows/1ca6bdcd-93f2-4609-9c4c-b8a232dccd84?tab=screens). The Wizard uses its own Windows controls, layout, and wording.

## Why WPF

The installer already uses WPF and C# on .NET 10. WPF provides a design-time editor and a modern [built-in Fluent theme](https://learn.microsoft.com/dotnet/desktop/wpf/whats-new/net90#fluent-theme), while retaining the installer’s existing PowerShell adapter and deployment model.

| Alternative | Implication for this Wizard |
| --- | --- |
| Windows Forms | Visual Studio has a form designer. Adopting Windows Forms would replace the Wizard's existing XAML, controls, and templates. |
| WinUI 3 | Microsoft's [runtime XAML tools](https://learn.microsoft.com/windows/apps/develop/ui/xaml-runtime-design-tools) provide live inspection and Hot Reload. The runtime preview requires a running app. |
| Tauri with Rust | A Rust host can be paired with a web UI. On Windows, [Tauri uses WebView2](https://v2.tauri.app/start/prerequisites/), which would become part of the installer's runtime requirements. |
| Slint with Rust | A native declarative UI option with a [live preview in VS Code](https://docs.slint.dev/latest/docs/slint/guide/tooling/vscode/). It would replace the current XAML and require testing the new deployment and accessibility behavior. |

The Wizard delegates package downloads, project setup, and verification to child processes. A UI or backend migration has no measured compute savings for this workload. If resource use becomes a problem, profile cold start, idle memory, and the time spent in installer child processes separately before choosing what to replace.
