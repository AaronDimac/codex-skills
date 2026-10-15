using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace AgentSkills.Installer;

public sealed class SkillChoice
{
    public bool Selected { get; set; }
    public required string Name { get; init; }
    public required string Title { get; init; }
    public required string Description { get; init; }
    public required string Installed { get; init; }
}

public partial class MainWindow : Window
{
    private readonly ObservableCollection<SkillChoice> choices = [];
    private readonly ReleaseService releases = new();
    private readonly string statePath = Path.Combine(InstallerPaths.Root, "settings.json");
    private string? powerShell;
    private string sourceMode = "release";
    private JsonObject? plan;
    private string? reviewedRequest;
    private string? logPath;
    private string? cancelPath;
    private bool busy;
    private readonly List<string> knownWorkspaces = [];
    private readonly List<string> knownProjects = [];
    private readonly TaskCompletionSource initialized = new();
    private static readonly string[] Providers = ["Codex", "Claude", "Gemini", "Copilot", "Cursor", "OpenCode", "Agents"];

    public MainWindow()
    {
        InitializeComponent();
        Skills.ItemsSource = choices;
        foreach (var name in Providers) ClientChoices.Children.Add(new CheckBox { Content = name, Tag = name });
        Loaded += async (_, _) =>
        {
            try
            {
                await Work(async () =>
                {
                    LoadSettings();
                    await CheckPowerShell();
                    if (string.IsNullOrEmpty(SourcePath.Text)) SourcePath.Text = await Task.Run(ReleaseService.EmbeddedBundle) ?? "";
                    if (powerShell is not null && Directory.Exists(SourcePath.Text)) await LoadCatalog();
                    else Status.Text = "Select a source and check prerequisites to begin.";
                    UpdateButtons();
                });
            }
            finally { initialized.TrySetResult(); }
        };
    }

    private InstallerBackend Backend() => new(powerShell ?? throw new InvalidOperationException("Install PowerShell 7.6+ and recheck prerequisites first."), SourcePath.Text, sourceMode == "release");

    private async Task Work(Func<Task> action)
    {
        if (busy) return;
        busy = true; UpdateButtons(); Progress.Visibility = Visibility.Visible;
        // Disable navigation and settings during any operation; cancellation remains available during apply.
        foreach (TabItem tab in Steps.Items) tab.IsEnabled = Steps.SelectedItem == tab;
        foreach (TabItem tab in Steps.Items) if (tab.Content is UIElement content) content.IsEnabled = Steps.Items.IndexOf(tab) == 4;
        try { await action(); }
        catch (Exception ex) { Status.Text = ex.Message; ResultText.AppendText(ex.Message + Environment.NewLine); }
        finally
        {
            busy = false; Progress.Visibility = Visibility.Collapsed; CancelButton.IsEnabled = false;
            foreach (TabItem tab in Steps.Items) tab.IsEnabled = true;
            foreach (TabItem tab in Steps.Items) if (tab.Content is UIElement content) content.IsEnabled = true;
            UpdateButtons();
        }
    }

    private async Task CheckPowerShell()
    {
        powerShell = await Prerequisites.FindPowerShellAsync();
        PrerequisiteStatus.Text = powerShell is null ? "PowerShell 7.6+ is missing or an older version takes precedence on PATH." : $"PowerShell ready: {powerShell}";
    }

    private async Task LoadCatalog()
    {
        ReleaseService.ValidateSource(SourcePath.Text);
        var inspect = await Backend().InvokeAsync("inspect", new JsonObject());
        CheckResult(inspect); logPath = inspect["logPath"]?.GetValue<string>();
        choices.Clear();
        foreach (var skill in inspect["catalog"]!.AsArray())
        {
            var name = skill!["name"]!.GetValue<string>();
            var installed = inspect["installations"]!.AsArray().Where(n => n?["name"]?.GetValue<string>() == name && n["exists"]?.GetValue<bool>() == true)
                .Select(n => $"{n!["provider"]}: {n["installedVersion"]?.GetValue<string>() ?? "unmanaged copy"}").ToList();
            foreach (var plugin in inspect["codex"]?["installed"]?.AsArray() ?? [])
                if (plugin?["name"]?.GetValue<string>() == skill["plugin"]?.GetValue<string>()) installed.Add($"Codex marketplace: {plugin!["version"]}");
            choices.Add(new SkillChoice { Name = name, Title = $"{skill["displayName"]}  ·  {skill["version"]}", Description = skill["description"]!.GetValue<string>(), Installed = installed.Count == 0 ? "Not installed for this user. Workspace copies are checked after choosing a workspace." : string.Join("; ", installed), Selected = choices.Count == 0 });
        }
        var codex = inspect["codex"]!;
        CodexStatus.Text = codex["available"]!.GetValue<bool>() ? "Codex marketplace commands are available." : $"{codex["message"]} Choose portable installation if needed.";
        plan = null; SaveSettings(); Status.Text = $"Loaded {choices.Count} {(choices.Count == 1 ? "capability" : "capabilities")}. Choose which ones to install or update.";
    }

    private JsonObject Request()
    {
        var skills = choices.Where(c => c.Selected).Select(c => c.Name).ToArray();
        var clients = ClientChoices.Children.OfType<CheckBox>().Where(c => c.IsChecked == true).Select(c => (string)c.Tag).ToArray();
        if (skills.Length == 0) throw new InvalidOperationException("Choose at least one capability.");
        if (clients.Length == 0) throw new InvalidOperationException("Choose at least one client.");
        if (Scope.SelectedIndex == 1 && !Directory.Exists(WorkspacePath.Text)) throw new InvalidOperationException("Select an existing workspace folder.");
        if (LiveInspection.IsChecked == true && !skills.Contains("unity-scene-context")) throw new InvalidOperationException("Select Unity Scene Context to configure live Unity inspection.");
        return new JsonObject
        {
            ["skills"] = new JsonArray(skills.Select(s => JsonValue.Create(s)).ToArray()),
            ["providers"] = new JsonArray(clients.Select(s => JsonValue.Create(s)).ToArray()),
            ["scope"] = Scope.SelectedIndex == 0 ? "User" : "Workspace", ["repoRoot"] = WorkspacePath.Text.Trim(),
            ["codexRoute"] = CodexRoute.SelectedIndex == 0 ? "marketplace" : "portable",
            ["setupProject"] = LiveInspection.IsChecked == true, ["unityProjectRoot"] = ProjectPath.Text.Trim(),
            ["installUnityCli"] = InstallCli.IsChecked == true, ["replaceUnityCli"] = ReplaceCli.IsChecked == true,
            ["unityCliPath"] = CliPath.Text.Trim(), ["installUnityPipeline"] = InstallPipeline.IsChecked == true,
            ["replaceUnityPipeline"] = ReplacePipeline.IsChecked == true, ["unityPipelineVersion"] = PipelineVersion.Text.Trim()
        };
    }

    private async Task CreatePlan()
    {
        var request = Request(); var requestText = request.ToJsonString();
        plan = await Backend().InvokeAsync("plan", request);
        CheckResult(plan); reviewedRequest = requestText; logPath = plan["logPath"]?.GetValue<string>();
        ApproveConflicts.IsChecked = false; ApproveMarketplace.IsChecked = false;
        var text = new StringBuilder();
        foreach (var warning in plan["warnings"]!.AsArray()) text.AppendLine("NOTICE: " + warning!.GetValue<string>()).AppendLine();
        foreach (var op in plan["operations"]!.AsArray())
        {
            text.AppendLine($"{op!["kind"]}: {op["name"]}").AppendLine($"  Destination: {op["destination"]}");
            if (op["version"] is not null) text.AppendLine($"  Version: {op["installedVersion"]?.ToString() ?? "not recorded"} → {op["version"]}");
            if (op["excludePath"] is not null) text.AppendLine($"  Local Git exclude entries: {op["excludePath"]}");
            if (op["collision"]?.GetValue<bool>() == true) text.AppendLine($"  MARKETPLACE REPLACEMENT: {op["previousRoot"]} → {op["destination"]}");
            if (op["kind"]?.GetValue<string>() == "project") text.AppendLine($"  Writes exporter code and local Git excludes. Pipeline requested: {op["installPipeline"]}; replacement: {op["replacePipeline"]}; target: {op["pipelineVersion"]}");
            foreach (var file in op["files"]!.AsArray().Where(f => f!["state"]!.GetValue<string>() != "same")) text.AppendLine($"  {file!["state"]}: {file["path"]}");
            text.AppendLine();
        }
        text.AppendLine("Existing files that change will be backed up under the installer's user data folder. Unknown files are preserved. No AI client or Unity Editor is installed by this operation.");
        ReviewText.Text = text.ToString(); GoTo(3);
        Status.Text = "Review the destinations and changes, then select Install / update.";
    }

    private async Task Apply()
    {
        if (plan is null || reviewedRequest != Request().ToJsonString()) { await CreatePlan(); Status.Text = "Selections changed. Review this fresh plan before installing."; return; }
        var request = Request(); request["planId"] = plan["planId"]!.DeepClone();
        var conflicts = plan["operations"]!.AsArray().SelectMany(op => op!["files"]!.AsArray()).Where(f => f!["state"]!.GetValue<string>() == "conflict").Select(f => f!["path"]!.GetValue<string>()).ToArray();
        if (conflicts.Length > 0 && ApproveConflicts.IsChecked != true) throw new InvalidOperationException("Customized files are blocked. Review and explicitly approve replacement, or keep your existing files.");
        request["replaceFiles"] = new JsonArray((ApproveConflicts.IsChecked == true ? conflicts : []).Select(s => JsonValue.Create(s)).ToArray());
        request["replaceMarketplace"] = ApproveMarketplace.IsChecked == true;
        cancelPath = Path.Combine(InstallerPaths.DirectoryFor("requests"), Guid.NewGuid().ToString("N") + ".cancel");
        request["cancelPath"] = cancelPath;
        GoTo(4); ResultText.Clear(); CancelButton.IsEnabled = true;
        Status.Text = "Installing. Stop requests take effect after the current operation settles.";
        try
        {
            var result = await Backend().InvokeAsync("apply", request, record => Dispatcher.Invoke(() =>
            {
                var data = record["data"]!;
                ResultText.AppendText(record["type"]?.GetValue<string>() == "log" ? data["message"]?.ToString() + Environment.NewLine : $"{data["name"]} · {data["kind"]}: {data["verification"]?["message"]?.ToString() ?? data["status"]?.ToString()}\n");
                ResultText.ScrollToEnd();
            }));
            logPath = result["logPath"]?.GetValue<string>();
            ResultText.AppendText($"\nResult: {result["status"]}\n{result["message"]}\nBackups and recovery plan: {result["backupRoot"]}\nDiagnostic log: {logPath}\n");
            Status.Text = result["status"]?.GetValue<string>() switch
            {
                "failed" => $"Installation needs attention: {result["message"]}",
                "cancelled" => "Installation stopped between operations. Completed steps remain installed; retry begins with a fresh review.",
                _ => "Installation finished. Review individual results; restart your AI client or start a new session to load skills."
            };
            TrackLocations(); SaveSettings(); plan = null;
        }
        finally { if (File.Exists(cancelPath)) File.Delete(cancelPath); cancelPath = null; }
    }

    private static void CheckResult(JsonObject result)
    {
        if (result["status"]?.GetValue<string>() == "failed") throw new IOException(result["message"]?.GetValue<string>() ?? "Installer failed.");
    }

    private void TrackLocations()
    {
        if (Directory.Exists(WorkspacePath.Text) && !knownWorkspaces.Contains(WorkspacePath.Text)) knownWorkspaces.Add(WorkspacePath.Text);
        if (Directory.Exists(ProjectPath.Text) && !knownProjects.Contains(ProjectPath.Text)) knownProjects.Add(ProjectPath.Text);
    }

    private void LoadSettings()
    {
        if (!File.Exists(statePath)) return;
        try
        {
            var settings = JsonNode.Parse(File.ReadAllText(statePath))!;
            SourcePath.Text = settings["sourceRoot"]?.GetValue<string>() ?? "";
            sourceMode = settings["sourceMode"]?.GetValue<string>() ?? "local";
            WorkspacePath.Text = settings["workspace"]?.GetValue<string>() ?? "";
            ProjectPath.Text = settings["project"]?.GetValue<string>() ?? "";
            foreach (var item in settings["workspaces"]?.AsArray() ?? []) knownWorkspaces.Add(item!.GetValue<string>());
            foreach (var item in settings["projects"]?.AsArray() ?? []) knownProjects.Add(item!.GetValue<string>());
            HistoryStatus.Text = $"Remembered locations: {knownWorkspaces.Count} workspaces, {knownProjects.Count} Unity projects.";
        }
        catch (JsonException) { Status.Text = "Saved settings could not be read. Select your source again."; }
    }

    private void SaveSettings()
    {
        Directory.CreateDirectory(InstallerPaths.Root);
        var settings = new { sourceRoot = SourcePath.Text, sourceMode, workspace = WorkspacePath.Text, project = ProjectPath.Text, workspaces = knownWorkspaces, projects = knownProjects };
        var temp = statePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(settings)); File.Move(temp, statePath, overwrite: true);
    }

    private static string? Folder(string title, string initial = "")
    {
        var dialog = new OpenFolderDialog { Title = title, Multiselect = false };
        if (Directory.Exists(initial)) dialog.InitialDirectory = initial;
        return dialog.ShowDialog() == true ? dialog.FolderName : null;
    }
    private static void Open(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
    private async void SelectSource(object sender, RoutedEventArgs e) { if (busy) return; var folder = Folder("Select the skills repository root", SourcePath.Text); if (folder is null) return; await Work(async () => { SourcePath.Text = folder; sourceMode = "local"; plan = null; await LoadCatalog(); }); }
    private async void ReloadSource(object sender, RoutedEventArgs e) => await Work(LoadCatalog);
    private async void DownloadRelease(object sender, RoutedEventArgs e) => await Work(async () => { Status.Text = "Downloading and verifying the latest stable GitHub release…"; SourcePath.Text = await releases.DownloadAsync(await releases.LatestAsync()); sourceMode = "release"; plan = null; SaveSettings(); if (powerShell is not null) await LoadCatalog(); else Status.Text = "Release downloaded. Install PowerShell and recheck to load the catalog."; });
    private async void Recheck(object sender, RoutedEventArgs e) => await Work(async () => { await CheckPowerShell(); if (powerShell is not null && Directory.Exists(SourcePath.Text)) await LoadCatalog(); });
    private async void InstallPowerShell(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        if (MessageBox.Show($"Download and install official PowerShell {Prerequisites.PinnedPowerShell} in your user data folder and add it to your user PATH? Existing agent applications must be restarted.", "Install PowerShell", MessageBoxButton.OKCancel, MessageBoxImage.Information) != MessageBoxResult.OK) return;
        await Work(async () => { powerShell = await Prerequisites.InstallPowerShellAsync(); await CheckPowerShell(); if (Directory.Exists(SourcePath.Text)) await LoadCatalog(); });
    }
    private void SelectWorkspace(object sender, RoutedEventArgs e) { if (busy) return; WorkspacePath.Text = Folder("Select the target workspace repository", WorkspacePath.Text) ?? WorkspacePath.Text; }
    private void SelectProject(object sender, RoutedEventArgs e) { if (busy) return; ProjectPath.Text = Folder("Select the Unity project containing Assets, Packages, and ProjectSettings", ProjectPath.Text) ?? ProjectPath.Text; }
    private void SelectCli(object sender, RoutedEventArgs e) { if (busy) return; var dialog = new OpenFileDialog { Title = "Select Unity CLI executable", Filter = "Executable|*.exe" }; if (dialog.ShowDialog() == true) CliPath.Text = dialog.FileName; }
    private async void Review(object sender, RoutedEventArgs e) => await Work(CreatePlan);
    private async void Next(object sender, RoutedEventArgs e) => await Work(async () => { switch (Steps.SelectedIndex) { case 0: if (!choices.Any(c => c.Selected)) throw new InvalidOperationException("Load a source and choose a capability."); GoTo(1); break; case 1: _ = Request(); GoTo(2); break; case 2: await CreatePlan(); break; case 3: await Apply(); break; default: GoTo(0); await LoadCatalog(); break; } });
    private void Back(object sender, RoutedEventArgs e) { if (!busy && Steps.SelectedIndex > 0) Steps.SelectedIndex--; }
    private void Retry(object sender, RoutedEventArgs e) { if (!busy) { plan = null; Steps.SelectedIndex = 3; ReviewText.Text = "Select Refresh plan to inspect current files and review the remaining work."; } }
    private void Cancel(object sender, RoutedEventArgs e) { if (cancelPath is not null) { File.WriteAllText(cancelPath, "cancel"); CancelButton.IsEnabled = false; Status.Text = "Stop requested. Waiting for the current operation to settle."; } }
    private async void Verify(object sender, RoutedEventArgs e) => await Work(async () => { var result = await Backend().InvokeAsync("verify", Request()); logPath = result["logPath"]?.GetValue<string>(); ResultText.Text = result.ToJsonString(new JsonSerializerOptions { WriteIndented = true }); GoTo(4); Status.Text = "Verification finished. Review the per-operation status."; });
    private void OpenData(object sender, RoutedEventArgs e) => Open(InstallerPaths.DirectoryFor("."));
    private void OpenSource(object sender, RoutedEventArgs e) { if (Directory.Exists(SourcePath.Text)) Open(SourcePath.Text); }
    private void OpenLog(object sender, RoutedEventArgs e) { if (logPath is not null && File.Exists(logPath)) Open(logPath); else Status.Text = "No diagnostic log is available yet."; }
    private async void AppUpdates(object sender, RoutedEventArgs e) => await Work(async () => { var release = await releases.LatestAsync(); Status.Text = $"Latest stable installer: {release.Tag}. Download the EXE to update the app; installed skills are updated separately."; Open(release.Page); });
    private void SetupLinks(object sender, RoutedEventArgs e) => Open("https://github.com/AaronDimac/codex-skills/blob/main/tools/installer/README.md#client-prerequisites");
    private void ScopeChanged(object sender, SelectionChangedEventArgs e) { if (CodexRoute is not null && Scope.SelectedIndex == 1) CodexRoute.SelectedIndex = 1; }
    private void StepChanged(object sender, SelectionChangedEventArgs e) { if (ReferenceEquals(e.Source, Steps)) UpdateButtons(); }
    private void GoTo(int step) { ((TabItem)Steps.Items[step]).IsEnabled = true; Steps.SelectedIndex = step; if (busy) foreach (TabItem tab in Steps.Items) tab.IsEnabled = Steps.SelectedItem == tab; }
    private void UpdateButtons() { if (NextButton is null) return; NextButton.IsEnabled = !busy; BackButton.IsEnabled = !busy && Steps.SelectedIndex > 0; NextButton.Content = Steps.SelectedIndex switch { 2 => "Review changes", 3 => "Install / update", 4 => "Back to capabilities", _ => "Next" }; }
    private void SelectHistory(object sender, RoutedEventArgs e)
    {
        if (busy) return;
        var dialog = new Window { Title = "Remembered locations", Width = 660, Height = 400, Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var panel = new DockPanel { Margin = new Thickness(16) }; var list = new ListBox();
        foreach (var path in knownWorkspaces) list.Items.Add("Workspace: " + path);
        foreach (var path in knownProjects) list.Items.Add("Unity: " + path);
        var use = new Button { Content = "Use selected location" }; DockPanel.SetDock(use, Dock.Bottom); panel.Children.Add(use); panel.Children.Add(list); dialog.Content = panel;
        use.Click += (_, _) => { if (list.SelectedItem is not string selected) return; if (selected.StartsWith("Workspace: ")) { WorkspacePath.Text = selected[11..]; Scope.SelectedIndex = 1; } else { ProjectPath.Text = selected[7..]; LiveInspection.IsChecked = true; } dialog.Close(); };
        dialog.ShowDialog();
    }
    private void WindowClosing(object? sender, CancelEventArgs e) { if (busy) { e.Cancel = true; Status.Text = "Wait for the current operation to finish. During installation, use Stop after current operation."; } else { SaveSettings(); releases.Dispose(); } }

    public async Task RenderSmokeTestAsync(string output)
    {
        await initialized.Task.WaitAsync(TimeSpan.FromMinutes(2));
        if (powerShell is null || choices.Count == 0) throw new InvalidOperationException("Packaged startup did not load the embedded catalog: " + Status.Text);
        var fixture = Path.Combine(Path.GetTempPath(), "agent-skills-ui-" + Guid.NewGuid().ToString("N"));
        var workspace = Path.Combine(fixture, "disposable workspace café"); Directory.CreateDirectory(workspace);
        WorkspacePath.Text = workspace; Scope.SelectedIndex = 1; CodexRoute.SelectedIndex = 1;
        ClientChoices.Children.OfType<CheckBox>().Single(c => (string)c.Tag == "Agents").IsChecked = true;
        try
        {
          foreach (var step in Enumerable.Range(0, 5))
          {
            if (step == 3) await Work(CreatePlan);
            if (step == 4)
            {
                await Work(Apply);
                if (!File.Exists(Path.Combine(workspace, ".agents", "skills", choices[0].Name, "SKILL.md"))) throw new InvalidOperationException("Desktop installation did not create the selected portable skill.");
            }
            GoTo(step); await Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle);
            UpdateLayout();
            if (!((TabItem)Steps.Items[step]).IsSelected || !NextButton.IsEnabled) throw new InvalidOperationException("Wizard navigation failed.");
            var bitmap = new RenderTargetBitmap((int)ActualWidth, (int)ActualHeight, 96, 96, PixelFormats.Pbgra32);
            bitmap.Render(this);
            var encoder = new PngBitmapEncoder(); encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var file = File.Create(Path.Combine(output, $"step-{step + 1}.png")); encoder.Save(file);
          }
        }
        finally { if (Path.GetFullPath(fixture).StartsWith(Path.GetFullPath(Path.GetTempPath()), StringComparison.OrdinalIgnoreCase)) Directory.Delete(fixture, true); }
        GoTo(0);
    }
}
